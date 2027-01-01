import Foundation
import PilotCore

/// The notes, canvases and pictures of another Mac. They may be on another drive or beside another app's files, so Pilot only
/// ever makes new files there: nothing that is there is written over, moved or removed, neither by opening a setup nor by
/// putting one back (spec setup-on-every-mac, after review 4).
struct SetupNotes {
    struct New { var root: SetupRoot, path: String, value: SetupValue }

    private let store: SetupStore
    private(set) var new: [New] = []
    private(set) var counts = SetupPlan.Counts()
    private(set) var left: [String] = []
    /// What is planned already, by the spelling the disk tells files apart by.
    private var planned: [String: String] = [:]

    /// What of `file` would come, and under which names. Nothing is written.
    init(_ file: Setup, store: SetupStore) throws {
        self.store = store
        var files: [New] = [], strange = 0
        for (place, value) in file.values.sorted(by: { $0.key < $1.key }) {
            // The file's own word for a kind is never trusted: this Pilot's marks say what may come, and where.
            guard case .file(let root, let path) = place, root != .support, case .goes? = store.marks.mark(file: "\(root.rawValue)/\(path)") else { continue }
            guard store.marks.belongs("\(root.rawValue)/\(path)") else { strange += 1; continue }
            files.append(New(root: root, path: path, value: file.value(place, value, home: store.home).plain))
        }
        if strange > 0 { left.append(SetupImport.strange(strange)) }
        for root in [SetupRoot.notes, .canvases] where store.isOut(root) && files.contains(where: { $0.root == root }) {
            left.append("Your \(root.rawValue) folder is not there, so nothing came into it: open the setup again once it is")
            files.removeAll { $0.root == root }
        }
        var renamed: [SetupRoot: [String: String]] = [.notes: [:], .canvases: [:]], names: [String: String] = [:]
        for file in files where file.path.contains("/") {
            let old = (file.path as NSString).lastPathComponent
            if let name = beside(file), name != old { renamed[file.root]?[old] = name }
        }
        // Read only when a canvas comes.
        let canvases = files.contains { $0.root == .canvases && !$0.path.contains("/") } ? try ids() : [:]
        for var file in files where !file.path.contains("/") && !["pins.json", ".style.json"].contains(file.path) {
            let canvas = file.root == .canvases ? (try? file.value.data()).flatMap { try? SetupJSON.read($0) } : nil
            // Pilot counts on with what is in a canvas: its marks' numbers and where they are.
            if let canvas, !store.marks.fits(canvas, at: .file(file.root, file.path)) {
                left.append("\(file.path): has a number in it that Pilot does not take")
                continue
            }
            if let moved = renamed[file.root], !moved.isEmpty { file.value = try Self.relinked(file.value, moved, canvas: file.root == .canvases) }
            if file.root == .notes, file.path == NoteStore.scratch, try Notes.isBlankScratch(String(decoding: file.value.data(), as: UTF8.self)) { continue }
            // One that was renamed here is here under its new name; with other words in it, both stay, each with its own id.
            if let id = canvas?.fields["id"]?.string, let there = canvases[id], SetupPlace.fold(there) != SetupPlace.fold(file.path) {
                if case .file(let hash) = look(file.root, there), hash == file.value.hash { continue }
                file.value = Self.copied(file.value)
            }
            if let name = beside(file), name != file.path { names[file.path] = name }
        }
        // This Mac's pins and its look of canvases stay as they are; where there are none, the other Mac's come.
        for var file in files where ["pins.json", ".style.json"].contains(file.path) {
            guard case .nothing = look(file.root, file.path), let json = try? SetupJSON.read(file.value.data()), store.marks.fits(json, at: .file(.canvases, file.path)) else { continue }
            if file.path == "pins.json" { file.value = .bytes(try SetupJSON.file(.array(json.items.compactMap(\.string).map { .string(names[$0] ?? $0) }))) }
            new.append(file)
        }
    }

    private enum There { case nothing, file(String), other }
    private func look(_ root: SetupRoot, _ path: String) -> There {
        if let hash = planned[SetupPlace.file(root, path).folded] { return .file(hash) }
        do { return try store.reachable(root, path) == .nothing ? .nothing : .file(SetupValue.sha(of: store.url(root, path)).hash) } catch { return .other }
    }

    /// Plans a file under its own name, or beside another of that name as "name 2"; the name it has in the end. One that is
    /// there already, under either name, is left.
    private mutating func beside(_ file: New) -> String? {
        let folder = (file.path as NSString).deletingLastPathComponent
        // A folder on the way that is a link, or is not one: nothing goes there, under any name.
        guard folder.isEmpty || store.isFolder(file.root, folder) else { left.append("\(file.path): its folder is not a plain one on this Mac"); return nil }
        for (n, name) in Self.names((file.path as NSString).lastPathComponent).enumerated() {
            let path = folder.isEmpty ? name : "\(folder)/\(name)", value = n > 0 && name.hasSuffix(".\(CanvasFile.fileExtension)") ? Self.copied(file.value) : file.value
            switch look(file.root, path) {
            case .file(let hash) where hash == value.hash: return name
            case .file, .other: continue
            case .nothing:
                new.append(New(root: file.root, path: path, value: value))
                planned[SetupPlace.file(file.root, path).folded] = value.hash
                if n == 0 { counts.added += 1 } else { counts.twice += 1 }
                return name
            }
        }
        return nil
    }

    /// "a.md", "a 2.md", "a 3.md" and so on.
    static func names(_ name: String) -> some Sequence<String> {
        let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        return (1...9_999).lazy.map { $0 == 1 ? name : "\(stem) \($0)" + (ext.isEmpty ? "" : ".\(ext)") }
    }

    /// The canvases that are here, by their own id.
    private func ids() throws -> [String: String] {
        var ids: [String: String] = [:]
        for name in try SetupStore.names(in: store.roots[.canvases]!) ?? [] where name.hasSuffix(".\(CanvasFile.fileExtension)") {
            guard (try? store.reachable(.canvases, name)) == .file, let data = try? Data(contentsOf: store.url(.canvases, name)), let id = (try? SetupJSON.read(data))?.fields["id"]?.string else { continue }
            ids[id] = name
        }
        return ids
    }

    /// A canvas beside the one it was needs an id of its own, the same each time the file is opened.
    private static func copied(_ value: SetupValue) -> SetupValue {
        guard let data = try? value.data(), case .object(var fields)? = try? SetupJSON.read(data), let id = fields["id"]?.string else { return value }
        var hex = Array(SetupValue.sha(Data((id + value.hash).utf8)).uppercased().prefix(32))
        for i in [20, 16, 12, 8] { hex.insert("-", at: i) }
        fields["id"] = .string(String(hex))
        return (try? SetupJSON.file(.object(fields))).map { value.with($0) } ?? value
    }

    /// A note's or a canvas's pictures under the names they have here.
    private static func relinked(_ value: SetupValue, _ renamed: [String: String], canvas: Bool) throws -> SetupValue {
        let data = try value.data()
        if canvas { return SetupHome.json(data) { renamed[$0] ?? $0 }.map { value.with($0) } ?? value }
        guard var text = String(data: data, encoding: .utf8) else { return value }
        for (old, new) in renamed.sorted(by: { $0.key < $1.key }) {
            let encoded = { (name: String) in name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name }
            for form in Set([old, encoded(old)]) {
                text = text.replacingOccurrences(of: "](\(NoteAttachments.folder)/\(form))", with: "](\(NoteAttachments.folder)/\(encoded(new)))")
            }
        }
        return value.with(Data(text.utf8))
    }
}

/// What opening a setup added to the notes and canvases (`Setups/Came`), one for each opening. Going back names them by it.
public struct SetupCame: Codable, Equatable, Sendable {
    /// The copy of this Mac's setup that was kept before it, and when it went through.
    public var kept: String, saved: Date
    /// The two folders as they were then, and each file by its root: "notes/Inbox 2.md". A name is in here before its file is
    /// made, so a stop never leaves one that nobody names.
    public var folders: [String: String], files: [String] = []
    public var left: [String] = []
    var isDone = false
}

extension SetupStore {
    private var came: URL { setups.appending(path: "Came", directoryHint: .isDirectory) }
    private func file(_ record: SetupCame) -> URL { came.appending(path: "\((record.kept as NSString).deletingPathExtension).json") }

    /// Every record there is, the oldest first.
    func records() -> [SetupCame] {
        ((try? Self.names(in: came)) ?? []).compactMap { name in (try? Data(contentsOf: came.appending(path: name))).flatMap { try? JSONDecoder().decode(SetupCame.self, from: $0) } }
            .sorted { ($0.saved, $0.kept) < ($1.saved, $1.kept) }
    }

    func write(_ record: SetupCame) throws {
        try FileManager.default.createDirectory(at: came, withIntermediateDirectories: true)
        try SetupJSON.line(record).write(to: file(record), options: .atomic)
        sync(file(record).path(percentEncoded: false))
    }

    /// The change went through: the other Mac's file waits for Pilot to run again, and its notes come then.
    func leaveNotes(_ waiting: WaitingSetup, before kept: String) throws {
        guard exists(waiting.incoming) else { return }
        try write(SetupCame(kept: kept, saved: now(), folders: [SetupRoot.notes, .canvases].reduce(into: [:]) { $0[$1.rawValue] = path(of: $1) }))
        guard rename(waiting.incoming.path(percentEncoded: false), waiting.notes.path(percentEncoded: false)) == 0 else { throw SetupError("the notes could not be kept for later") }
    }

    /// The files that came since `then` and are still there, as paths: notes and canvases first, then their pictures.
    public func stayed(since then: Date) -> [String] { records().filter { $0.saved >= then }.flatMap(there) }
    public func came(after kept: String) -> SetupCame? { records().last { $0.kept == kept } }
    func there(_ record: SetupCame) -> [String] {
        record.files.sorted { ($0.split(separator: "/").count, $0) < ($1.split(separator: "/").count, $1) }.compactMap { name in
            guard let slash = name.firstIndex(of: "/"), let folder = record.folders[String(name[..<slash])] else { return nil }
            let path = folder + (folder.hasSuffix("/") ? "" : "/") + name[name.index(after: slash)...]
            var facts = stat()
            return lstat(path, &facts) == 0 ? path : nil
        }
    }

    /// Makes one new file, whole or not at all. A name that somebody took meanwhile is left to them.
    fileprivate func add(_ new: SetupNotes.New, halt: (String) throws -> Void) throws {
        guard try reachable(new.root, new.path) == .nothing, !isOut(new.root) else { throw SetupError("something of that name is there now, or the folder is not") }
        // A folder the person picked is never made: without it, its drive is out.
        if !picked.contains(new.root) { try FileManager.default.createDirectory(at: roots[new.root]!, withIntermediateDirectories: true) }
        var at = path(of: new.root)
        for part in new.path.split(separator: "/").dropLast() {
            at += (at.hasSuffix("/") ? "" : "/") + part
            guard mkdir(at, 0o755) == 0 || errno == EEXIST else { throw SetupError("its folder could not be made") }
        }
        let url = url(new.root, new.path), part = Self.part(url).path(percentEncoded: false)
        do {
            _ = try half(new.value.data(), for: url, as: new.value)
            try halt("half \(new.root.rawValue)/\(new.path)")
            guard renamex_np(part, url.path(percentEncoded: false), UInt32(RENAME_EXCL)) == 0 else {
                throw SetupError(errno == EEXIST ? "something of that name is there now" : errno == ENOTSUP ? "its drive cannot take new files safely" : String(cString: strerror(errno)))
            }
        } catch let error where !(error is SetupHalt) { unlink(part); throw error }
    }

    /// `data` beside `url` under a name of its own, its bytes on the disk before anyone gives it its name; the path it has.
    func half(_ data: Data, for url: URL, mode: Int = 0o644, over there: String? = nil, as value: SetupValue? = nil) throws -> String {
        let part = Self.part(url), half = part.path(percentEncoded: false)
        try? FileManager.default.removeItem(at: part)
        try data.write(to: part, options: .withoutOverwriting)
        if let there { _ = copyfile(there, half, nil, copyfile_flags_t(COPYFILE_XATTR)) }
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: half)
        // A note keeps its day: the list is sorted by it.
        var dates: [FileAttributeKey: Any] = [:]
        dates[.creationDate] = value?.created
        dates[.modificationDate] = value?.modified
        if !dates.isEmpty { try? FileManager.default.setAttributes(dates, ofItemAtPath: half) }
        guard sync(half, F_BARRIERFSYNC) else { throw SetupError("\(url.lastPathComponent) could not be written.") }
        return half
    }

    /// What a write has made so far, beside its file; one a stop left is cleared at the next start.
    static func part(_ url: URL) -> URL {
        url.deletingLastPathComponent().appending(path: ".pilot-part-\(SetupValue.sha(Data(url.lastPathComponent.utf8)).prefix(16))")
    }

    func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }
}

extension SetupApply {
    /// Puts the other Mac's notes in, once Pilot runs again after a change that went through; nil when none wait. What is not
    /// in after it is named, and opening the setup again brings it: nothing waits for a drive.
    @discardableResult public func addNotes() throws -> SetupCame? {
        let waiting = WaitingSetup(in: store.setups)
        guard waiting.hasNotes else { return nil }
        defer { if store.records().last?.isDone != false { try? FileManager.default.removeItem(at: waiting.notes) } }
        guard var record = store.records().last, !record.isDone else { return nil }
        do {
            let notes = try SetupNotes(SetupFile.read(waiting.notes), store: store)
            // What a stop left half made.
            for name in record.files {
                guard let (root, path) = SetupPlace("file:\(name)")?.path, store.isFolder(root, (path as NSString).deletingLastPathComponent) else { continue }
                unlink(SetupStore.part(store.url(root, path)).path(percentEncoded: false))
            }
            let coming = notes.new.map { "\($0.root.rawValue)/\($0.path)" }
            record.files = Set(record.files).union(coming.filter { !["notes/pins.json", "canvases/.style.json"].contains($0) }).sorted()
            try halt("names")
            try store.write(record)
            var failed: [String] = []
            for (new, name) in zip(notes.new, coming) {
                do { try halt("add \(name)"); try store.add(new, halt: halt) } catch let error where !(error is SetupHalt) {
                    // Whatever has that name is not ours to call one that came.
                    record.files.removeAll { $0 == name }
                    failed.append("\((new.path as NSString).lastPathComponent): did not come, \(error.localizedDescription)")
                }
            }
            record.left = notes.left + failed
        } catch let error where !(error is SetupHalt) { record.left.append("The notes did not come: \(error.localizedDescription)") }
        record.isDone = true
        try halt("came")
        try store.write(record)
        return record
    }
}
