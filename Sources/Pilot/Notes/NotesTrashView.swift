import PilotCore
import SwiftUI

/// The notes' Trash in the list's place (Sven, 2026-12-13): the panel's drawer and the Notes page's list both show it.
/// Each trashed note with when it went and how long it has left, Restore and Delete forever; Empty Bin at the foot,
/// whose first press asks, as it is for good. Escape or the back arrow brings the list back.
struct NotesTrashView: View {
    @Environment(\.style) private var style
    @Bindable var model: NotesModel
    /// On the Notes page: the row heights and the foot match its list's.
    let docked: Bool

    private var notes: [TrashedNote] { model.trashShown ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                NotesHeadButton(symbol: "chevron.left", label: "Back to your notes") { model.closeTrash() }
                Text("Bin").styleText(\.strong).foregroundStyle(style.color(\.text))
                Spacer(minLength: 4)
                if !notes.isEmpty {
                    Text(ExtensionsPageView.plural(notes.count, "note")).styleText(\.mono).foregroundStyle(style.color(\.text3))
                }
            }
            .padding(.horizontal, 10).frame(height: docked ? 40 : 46)
            .overlay(alignment: .bottom) { EdgeRule() }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    Text(NoteTrash.rule).styleText(\.caption).foregroundStyle(style.color(\.text3))
                        .padding(.horizontal, 10).padding(.vertical, 8)
                    if notes.isEmpty {
                        Text("The Bin is empty").styleText(\.caption).foregroundStyle(style.color(\.text3))
                            .padding(.horizontal, 10).frame(minHeight: 30)
                    }
                    ForEach(notes) { note in NotesTrashRow(model: model, note: note) }
                }
                .padding(.horizontal, 6).padding(.bottom, 10)
            }
            .scrollIndicators(.never)
            .fadesAtEdges()
            foot
        }
    }

    /// Empty Bin, then its question: how many go, for good.
    private var foot: some View {
        HStack(spacing: 8) {
            if model.confirmingEmpty {
                Text("Delete \(ExtensionsPageView.plural(notes.count, "note")) for good?")
                    .styleText(\.caption).foregroundStyle(style.color(\.text2)).lineLimit(1)
                Spacer(minLength: 4)
                Button("Keep") { model.confirmingEmpty = false }.buttonStyle(.pilot).controlSize(.small).focusable(false)
                Button("Delete") { model.emptyTrash() }.buttonStyle(PilotButtonStyle(primary: true, destructive: true))
                    .controlSize(.small).focusable(false)
            } else {
                NotesKeyHints(hints: NotesText.trashKeys)
                Spacer(minLength: 4)
                Button("Empty Bin") { model.emptyTrash() }.buttonStyle(.pilotDestructive)
                    .controlSize(.small).focusable(false).disabled(notes.isEmpty)
                    .help("Deletes every note in the Bin for good")
            }
        }
        .padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 36)
        .overlay(alignment: .top) { EdgeRule() }
    }
}

/// A trashed note: its title over when it went and the days it has left, Restore and Delete forever beside it.
private struct NotesTrashRow: View {
    @Environment(\.style) private var style
    let model: NotesModel
    let note: TrashedNote

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                Text(note.title).styleText(\.strong).foregroundStyle(style.color(\.text2))
                Text(NotesText.trashed(note, now: .now)).styleText(\.caption).foregroundStyle(style.color(\.text3))
            }
            .lineLimit(1)
            Spacer(minLength: 4)
            NotesHeadButton(symbol: "arrow.uturn.backward", label: "Restore") { model.restore(note.id) }
            NotesHeadButton(symbol: "trash", label: "Delete forever") { model.deleteForever(note.id) }
        }
        .padding(.leading, 10).padding(.trailing, 6).padding(.vertical, 5)
        .frame(minHeight: 44)
        .contentShape(.rect)
        .accessibilityElement(children: .contain)
    }
}
