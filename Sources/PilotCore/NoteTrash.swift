import Foundation

/// A note in the notes' own Trash (Sven, 2026-12-13): Move to Trash moves it at once, with no question, into the notes
/// folder's hidden `.trash-notes/`, where it waits `NoteTrash.days` days for Restore, then goes for good.
public struct TrashedNote: Equatable, Identifiable, Sendable {
    /// Its file's name in the Trash folder.
    public let id: String
    /// The name it had in the notes folder, which Restore gives it back when that name is free.
    public let name: String
    /// Its title, read when the Trash was listed.
    public let title: String
    /// When it went to the Trash: its record's, else its file's last change.
    public let trashed: Date
    /// It was pinned; Restore pins it again.
    public let pinned: Bool
    /// When it goes for good.
    public var expires: Date { trashed.addingTimeInterval(NoteTrash.keep) }

    public init(id: String, name: String, title: String, trashed: Date, pinned: Bool) {
        self.id = id; self.name = name; self.title = title; self.trashed = trashed; self.pinned = pinned
    }
}

/// The Trash's rules: where it is, how long a note stays, the record kept per note.
public enum NoteTrash {
    /// The folder in the notes folder: hidden, so Finder, a vault app and the note list pass it by. Not ".trash", which
    /// Obsidian keeps for its own in a vault's root.
    public static let folder = ".trash-notes"
    /// A trashed note goes for good this many days after it was trashed.
    public static let days = 30
    static let keep = TimeInterval(days * 86_400)
    /// The records' file in the Trash folder.
    static let recordsFile = "trash.json"
    /// The help's words for the rule.
    public static let rule = "Notes stay in the Trash for \(days) days. Then they are deleted for good."
    /// Each trashed file's record: the name it had, when it went, whether it was pinned. The folder is the truth: a file
    /// with no record still lists, dated by its last change, and still expires.
    struct Record: Codable, Equatable {
        var name: String
        var trashed: Date
        var pinned: Bool
    }

    /// The records of the Trash folder `trash`.
    static func records(in trash: URL) -> JSONFile<[String: Record]> { JSONFile(url: trash.appending(path: recordsFile), ownFolder: true) }
}

/// A trashed note's name that is not one: refused before any move or delete.
public struct NoteNotInTrash: LocalizedError, Equatable {
    public let id: String
    public var errorDescription: String? { "no note \(id) in the Trash" }
}

extension NoteStore {
    var trashFolder: URL { folder.appending(path: NoteTrash.folder, directoryHint: .isDirectory) }

    /// Loads the records, lets `change` edit them and saves them.
    private func updateRecords(_ change: (inout [String: NoteTrash.Record]) throws -> Void) throws {
        let file = NoteTrash.records(in: trashFolder)
        var records = try file.load(or: [:])
        try change(&records)
        try file.save(records)
    }

    /// Moves a note to the Trash and drops its pin; never Scratch. Its pictures stay in attachments/ for Restore; they go
    /// when it goes for good. Returns its name in the Trash (nil for Scratch), a free one when the Trash has its name.
    @discardableResult
    public func trash(_ id: String) throws -> String? {
        guard id != Self.scratch else { return nil }
        try PilotFolder.refuseInside(folder.appending(path: id), "a note in Pilot's folder")
        let fm = FileManager.default
        try fm.createDirectory(at: trashFolder, withIntermediateDirectories: true)
        let name = NotesFolder.freeName(id, taken: try NotesFolder.taken(in: trashFolder))
        let pinned = try loadPins().contains(id)
        try fm.moveItem(at: folder.appending(path: id), to: trashFolder.appending(path: name))
        try updateRecords { $0[name] = .init(name: id, trashed: now(), pinned: pinned) }
        if pinned { try setPinned(id, false) }
        return name
    }

    /// The Trash, newest first, those past their days left out (purgeTrash deletes them).
    public func trashed() throws -> [TrashedNote] {
        let now = now()
        return try entries().filter { $0.expires > now }.map { entry in
            let text = try String(contentsOf: trashFolder.appending(path: entry.id), encoding: .utf8)
            return TrashedNote(id: entry.id, name: entry.record?.name ?? entry.id, title: Notes.title(of: text),
                               trashed: entry.trashed, pinned: entry.record?.pinned ?? false)
        }
        .sorted { ($0.trashed, $1.id) > ($1.trashed, $0.id) }
    }

    /// The Trash's files with their records and dates, none read: the listing and the purge's.
    private func entries() throws -> [(id: String, record: NoteTrash.Record?, trashed: Date, expires: Date)] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: trashFolder.path) else { return [] }
        let records = try NoteTrash.records(in: trashFolder).load(or: [:])
        let files = try fm.contentsOfDirectory(at: trashFolder, includingPropertiesForKeys: [.contentModificationDateKey])
        return try files.filter { $0.pathExtension.lowercased() == "md" }.map { url in
            let id = url.lastPathComponent, record = records[id]
            let trashed = try record?.trashed ?? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast
            return (id, record, trashed, trashed.addingTimeInterval(NoteTrash.keep))
        }
    }

    /// Puts a trashed note back under the name it had, or a free one ("name 2.md") when a note has it now, pinned again
    /// when it was. Returns its id in the notes folder.
    @discardableResult
    public func restore(_ trashID: String) throws -> String {
        let url = try trashFile(trashID)
        let record = try NoteTrash.records(in: trashFolder).load(or: [:])[trashID]
        let name = NotesFolder.freeName(record?.name ?? trashID, taken: try NotesFolder.taken(in: folder))
        try FileManager.default.moveItem(at: url, to: folder.appending(path: name))
        try updateRecords { $0[trashID] = nil }
        if record?.pinned == true { try setPinned(name, true) }
        return name
    }

    /// Deletes a trashed note for good, and the pictures only it showed: none another note shows, in the folder or the Trash.
    public func deleteForever(_ trashID: String) throws { try deleteForever([trashID]) }

    /// Empties the Trash for good; returns how many notes went.
    @discardableResult
    public func emptyTrash() throws -> Int { try deleteForever(try entries().map(\.id)) }

    /// Deletes for good the notes trashed `NoteTrash.days` days ago or more; returns how many went.
    @discardableResult
    public func purgeTrash() throws -> Int {
        let now = now()
        return try deleteForever(try entries().filter { $0.expires <= now }.map(\.id))
    }

    /// Deletes trashed notes for good in one pass: their files, then the records and the pictures only they showed.
    @discardableResult
    private func deleteForever(_ ids: [String]) throws -> Int {
        guard !ids.isEmpty else { return 0 }
        var images: [String] = []
        for id in ids {
            let url = try trashFile(id)
            images += NoteAttachments.references(in: (try? String(contentsOf: url, encoding: .utf8)) ?? "")
            try FileManager.default.removeItem(at: url)
        }
        try updateRecords { records in ids.forEach { records[$0] = nil } }
        try dropPictures(images)
        return ids.count
    }

    /// A trashed note's file: refused unless `id` names a .md file straight in the Trash folder, so nothing outside it is
    /// ever moved or deleted from here.
    private func trashFile(_ id: String) throws -> URL {
        let url = trashFolder.appending(path: id)
        guard !id.contains("/"), (id as NSString).pathExtension.lowercased() == "md",
              NotesFolder.same(url.deletingLastPathComponent(), trashFolder),
              FileManager.default.fileExists(atPath: url.path) else { throw NoteNotInTrash(id: id) }
        return url
    }

    /// Deletes those of `images` in attachments/ that no note shows, in the folder or the Trash.
    private func dropPictures(_ images: [String]) throws {
        guard !images.isEmpty else { return }
        let fm = FileManager.default
        let notes = [folder, trashFolder].flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            .filter { $0.pathExtension.lowercased() == "md" }
        let shown = notes.flatMap { NoteAttachments.references(in: (try? String(contentsOf: $0, encoding: .utf8)) ?? "") }
        for name in Set(images).subtracting(shown) {
            let image = folder.appending(path: NoteAttachments.folder).appending(path: name)
            if fm.fileExists(atPath: image.path) { try fm.removeItem(at: image) }
        }
    }
}
