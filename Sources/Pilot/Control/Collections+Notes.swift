import Foundation
import PilotCore

extension ControlVerbs {
    /// The quick notes as a collection (CLI W12): list in the Notes page's order, add as its New note, remove as its Move
    /// to Trash, after Allow (the page asks nothing: it has Undo). Scratch never goes.
    func registerNoteCollection(_ app: ControlNotes) {
        register(ControlCollection("notes", help: "Quick notes in the notes folder, Scratch first; add makes one, remove moves one to the notes' Trash after Allow (pilot note trashed lists it, restore brings it back).",
                                   fields: [.init("text", help: "the new note's text; its first line is its title", required: false)],
                                   rowKey: "id", asks: [.remove],
                                   list: { () throws(ControlError) in
            app.rows(try app.notes())
        },
                                   askerAdd: { args, _ throws(ControlError) in
            let note = try app.io("the note was not made") { try app.model().create(text: args.value("text") ?? "") }
            return .object(try app.saved(note.id))
        }, askerRemove: { args, peer throws(ControlError) in
            let note = try app.note(try args.word(0, "note id (pilot list notes lists them)"))
            try ControlNotes.refuseScratch(note)
            // Read again after Allow, so a note renamed meanwhile denies.
            @MainActor func ask() -> ControlGate.Ask {
                ControlGate.Ask("Move “\((try? app.note(note.id))?.title ?? note.id)” to the Trash", "the notes' Trash keeps it \(NoteTrash.days) days")
            }
            return try await app.gate.allow(ask(), peer: peer) { () throws(ControlError) in try app.trash(note) }
        }))
    }
}
