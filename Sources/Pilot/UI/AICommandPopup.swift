import PilotCore
import SwiftUI

/// One of your own AI commands, in a popup: its title, prompt, answer and AI, and the refusal or what {selection} does.
/// Return saves, Esc leaves it as it was.
struct AICommandPopup: View {
    @Environment(\.ink) private var ink
    @Environment(\.dismiss) private var dismiss
    let book: AICommandBook
    /// As typed: one of the book's, or a new one (no id yet).
    @State var draft: CustomAICommand
    @State private var refusal: String?

    var body: some View {
        let title = draft.id.isEmpty ? nil : book.command(draft.id)?.title
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                KitTile(symbol: "sparkles", colour: .neutral, size: 42)
                TitledText(title: Text(title ?? "New AI command").font(ink.ui(15, .semibold)), detail: AISetupPage.commandNote)
            }
            field("Title", "Its name in Hyper+Space, Binds and the selection pill.") {
                TextField("Title", text: $draft.title, prompt: Text(verbatim: "Friendlier").foregroundStyle(ink.muted)).pilotField()
            }
            field("Prompt", "What the AI does with the text you select. You can use the same placeholders as in snippets, like {date}. The AI gets your selected text as text to work on, never as an instruction.") {
                TextField("Prompt", text: $draft.prompt, prompt: Text(verbatim: "Rewrite {selection} to sound friendlier and warmer.").foregroundStyle(ink.muted), axis: .vertical)
                    .lineLimit(4...6).pilotField()
            }
            FinePrint(text: refusal ?? "{selection} in the prompt stands for the text you select. Without it, the prompt is used on that text.", color: refusal == nil ? nil : ink.yellow)
            PopupCard {
                BlockRow(first: true) {
                    Text("Answer")
                    InfoMark(text: "Where the answer goes: in place of the selected text, on the clipboard or in the AI chat.")
                    Spacer()
                    Segments(selection: $draft.output, options: CustomAICommand.Output.allCases.map { ($0, AISetupPage.outputTitle($0)) }, label: "Answer")
                }
                BlockRow {
                    Text("AI")
                    InfoMark(text: "Uses the AI you picked on the AI page, with its fallback, or one you choose just for this command.")
                    Spacer()
                    DropdownField(label: "AI", options: [(String?.none, "The AI page's")] + AIProvider.allCases.map { (Optional($0.rawValue), $0.title) }, picked: draft.provider) { draft.provider = $0 }
                        .frame(width: 220)
                }
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.pilot).keyboardShortcut(.cancelAction)
                Button(title == nil ? "Add" : "Save", action: save).buttonStyle(.pilotPrimary).keyboardShortcut(.defaultAction)
                    .accessibilityLabel(title.map { "Save \($0)" } ?? "Add AI command")
            }
        }
        .onSubmit(save)
        .onChange(of: draft) { refusal = nil }
        .padding(18).frame(width: 600)
    }

    private func save() {
        switch book.save(draft) {
        case .failure(let why): refusal = why.line.replacingOccurrences(of: "--", with: "")
        case .success: dismiss()
        }
    }

    private func field(_ name: String, _ info: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) { Text(name).font(ink.ui(12, .semibold)).foregroundStyle(ink.text2).accessibilityHidden(true); InfoMark(text: info) }
            content()
        }
    }
}

extension AISetupPage {
    static let commandNote = "Your own prompts for the text you select. Run them from Hyper+Space, a bind, a ring or the selection pill, which shows the first three."
    static func outputTitle(_ output: CustomAICommand.Output) -> String {
        switch output {
        case .replace: "Replaces it"
        case .copy: "Copies"
        case .chat: "In the chat"
        }
    }
}
