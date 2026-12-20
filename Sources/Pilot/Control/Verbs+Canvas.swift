import Foundation
import PilotCore

/// What `pilot canvas` reaches (spec canvas T1): the canvases folder, the pins the launcher keeps, and the canvas windows'
/// processes. Tests hand in a store over a folder of their own, so Sven's canvases are never read or written.
@MainActor
final class ControlCanvases {
    var store: @MainActor () -> CanvasStore = { CanvasStore() }
    var pins: CanvasPins = .shared
    /// Opens a canvas's window (its own process, spec canvas T3); nil in a run that opens none.
    var open: (@MainActor (CanvasStore.Entry) throws -> Void)? = { try CanvasProcess.shared.open($0) }
    /// The open canvas's process, asked to do a thing to its file (One writer per canvas): true once it answered.
    var ask: @MainActor (String, CanvasProcess.Request) async -> Bool = { await CanvasProcess.shared.ask($0, $1) }
    var isOpen: @MainActor (String) -> Bool = { CanvasProcess.shared.isOpen($0) }
    /// The open canvas's whole answer to a request (`view`, `add`, `style`, `export`).
    var answer: @MainActor (String, CanvasProcess.Request) async -> [String: Any]? = { await CanvasProcess.shared.answer($0, $1) }
    /// Closes an open canvas's window (saved first).
    var close: @MainActor (String) async -> Bool = { await CanvasProcess.shared.ask($0, .close) }
    var trash: FileOps.Trash = FileOps.systemTrash
    /// Asks Allow before a canvas leaves the canvases folder for the Trash; the rest stays in the folder and is undone there.
    var gate = AllowPrompt.gate

    func io<T>(_ what: String, _ body: () throws -> T) throws(ControlError) -> T {
        do { return try body() } catch { throw ControlError(.badValue, "\(what): \(error.localizedDescription)") }
    }

    /// The flags `view`, `add`, `style` and `export` take.
    static let flags: [(String, String)] = [
        ("zoom", "view: the zoom, 0.1 to 30"), ("x", "view: the canvas point at the window's left; add: the mark's left or start"),
        ("y", "view: the canvas point at the window's top; add: the mark's top or start"), ("fit", "view: every mark in view"),
        ("kind", "add: rectangle, ellipse, diamond, line, arrow or text"), ("width", "add: a box's width"), ("height", "add: a box's height"),
        ("x2", "add: a line's or arrow's end"), ("y2", "add: a line's or arrow's end"), ("text", "add: a text's words"),
        ("filled", "add: a filled box"), ("colour", "add: the mark's colour, #RRGGBB"), ("file", "add: a picture's file (--kind picture)"),
        ("look", "style: whiteboard, sketch or custom"), ("ground", "style: the page's colour, #RRGGBB (Custom)"),
        ("pattern", "style: none, dots, grid or lines"), ("sketchy", "style: hand-drawn lines, true or false"), ("to", "export: the .png file"),
    ]

    /// A window goes by id: while a copy holds the same one, the window could be the other file's, so it is refused.
    func unshared(_ e: CanvasStore.Entry) throws(ControlError) {
        let holders = store().list().filter { $0.id == e.id }
        guard holders.count == 1 else {
            throw ControlError(.badValue, "\(holders.map(\.title).joined(separator: " and ")) hold one id: duplicate one, then trash it, to give it its own")
        }
    }

    /// The canvas asked about, read again by its file.
    func entry(at e: CanvasStore.Entry) throws(ControlError) -> CanvasStore.Entry {
        guard let now = store().entry(at: e.url) else { throw ControlError(.badValue, "\(e.title) moved; pilot canvas list lists it") }
        return now
    }

    /// A `view`, `add` or `style` written into a canvas no window has open.
    static func apply(_ request: [String: JSONValue], to e: CanvasStore.Entry, in store: CanvasStore) throws {
        var file = try store.load(e.url)
        var object = request.mapValues(\.foundation)
        switch request["do"] {
        case .string("add"):
            try CanvasMarks.keepPicture(&object)
            guard let mark = CanvasMarks.mark(object, colour: file.style.ink) else { throw CanvasStore.Problem("no such mark: give --kind and --x, --y") }
            var page = MarkupDocument(size: CGSize(width: 1, height: 1), marks: file.marks)
            _ = page.add(mark.kind, colour: mark.colour, size: mark.size, face: mark.face)
            file.marks = page.marks
        case .string("style"):
            guard let style = CanvasMarks.style(object, from: file.style) else { throw CanvasStore.Problem("no such style") }
            file.marks = CanvasStyle.reinked(file.marks, from: file.style, to: style)
            file.style = style
        default:
            var v = file.view ?? CanvasViewport.fit(file.bounds, in: CGSize(width: 1000, height: 700))
            if object["fit"] as? Bool == true { v = CanvasViewport.fit(file.bounds, in: CGSize(width: 1000, height: 700)) }
            if let z = object["zoom"] as? Double { v = CanvasViewport(offset: v.offset, zoom: z) }
            if let x = object["x"] as? Double, let y = object["y"] as? Double { v.offset = CGPoint(x: x, y: y) }
            file.view = v
        }
        file.edited = Date()
        try store.save(file, to: e.url)
    }

    func entry(_ word: String) throws(ControlError) -> CanvasStore.Entry {
        let store = store()
        do { return try store.find(word) } catch { throw ControlError(.badValue, error.localizedDescription) }
    }

    /// Every canvas as the launcher lists it: pinned first, then by last edit.
    func entries() -> [CanvasStore.Entry] { pins.ordered(store().list()) }

    func row(_ e: CanvasStore.Entry) -> [String: JSONValue] {
        var row: [String: JSONValue] = ["id": .string(e.id), "title": .string(e.title), "path": .string(e.url.path(percentEncoded: false)),
                                        "edited": .string(e.edited.ISO8601Format()), "marks": .number(Double(e.marks)),
                                        "pinned": .bool(pins.has(e.id)), "open": .bool(isOpen(e.id))]
        row["problem"] = e.problem.map(JSONValue.string)
        return row
    }

    /// One canvas whole: its row, style, view and each mark's kind and bounds.
    func full(_ e: CanvasStore.Entry) throws(ControlError) -> [String: JSONValue] {
        var full = row(e)
        let store = store()
        let file = try io("\(e.title) does not read") { try store.load(e.url) }
        full["style"] = .object(["look": .string(file.style.look.rawValue), "ground": .string(String(format: "#%06X", file.style.ground)),
                                 "pattern": .string(file.style.pattern.rawValue), "sketchy": .bool(file.style.sketchy),
                                 "picture": file.style.picture.map(JSONValue.string) ?? .null])
        full["view"] = file.view.map { .object(["x": .number($0.offset.x), "y": .number($0.offset.y), "zoom": .number($0.zoom)]) } ?? .null
        full["version"] = .number(Double(file.version))
        full["created"] = .string(file.created.ISO8601Format())
        full["marks"] = .array(file.marks.map { mark in
            let b = mark.bounds
            return .object(["kind": .string(CanvasMarks.kindName(mark.kind)), "colour": .string(String(format: "#%06X", mark.colour)),
                            "x": .number(b.minX.rounded()), "y": .number(b.minY.rounded()),
                            "width": .number(b.width.rounded()), "height": .number(b.height.rounded())])
        })
        return full
    }
}

/// The canvases pinned in the launcher, first in its list (spec canvas, Decisions): the main app's own defaults, never
/// the canvas files, so a pin never writes a canvas an open window is writing.
@MainActor
struct CanvasPins {
    static let key = "canvas.pinned"
    static let shared = CanvasPins(defaults: .pilot())
    let defaults: UserDefaults

    var ids: [String] { defaults.stringArray(forKey: Self.key) ?? [] }
    func has(_ id: String) -> Bool { ids.contains(id) }

    func set(_ id: String, _ on: Bool) {
        var ids = ids.filter { $0 != id }
        if on { ids.insert(id, at: 0) }
        defaults.set(ids, forKey: Self.key)
    }

    /// Pinned first, in pin order, then the rest as given (last edit first); every file holding a pinned id stays listed.
    func ordered(_ entries: [CanvasStore.Entry]) -> [CanvasStore.Entry] {
        let order = ids
        let pinned = order.flatMap { id in entries.filter { $0.id == id } }
        return pinned + entries.filter { !order.contains($0.id) }
    }
}

/// The kinds' names as `pilot canvas` prints and takes them.
enum CanvasMarks {
    static func kindName(_ kind: Mark.Kind) -> String {
        switch kind {
        case .arrow: "arrow"
        case .rect: "rectangle"
        case .ellipse: "ellipse"
        case .text: "text"
        case .pen: "pen"
        case .highlight: "highlighter"
        case .blur, .blurText: "blur"
        case .box: "redact"
        case .step: "step"
        case .spotlight: "spotlight"
        case .measure: "ruler"
        case .magnify: "magnifier"
        case .diamond: "diamond"
        case .picture: "picture"
        case .line: "line"
        }
    }
}

extension ControlVerbs {
    /// `pilot canvas …`: the canvases the launcher lists and their windows (spec canvas).
    func registerCanvas(_ app: ControlCanvases) {
        let words = ["list", "new", "show", "rename", "pin", "unpin", "duplicate", "trash", "open", "close", "view", "add", "style", "export"]
        let index = JSONValue.array(words.map(JSONValue.string))
        let detail: [String: String] = [
            "list": "pilot canvas list: every canvas, pinned first, then by last edit: id, title, path, edited, marks, pinned, open; problem names a file that does not read.",
            "new": "pilot canvas new [--title <title>]: a new canvas in the style kept for new canvases, named by the date unless titled; answers its row.",
            "show": "pilot canvas show <canvas>: one canvas whole: its row, style, view and each mark's kind, colour and bounds in canvas points. <canvas> is an id, a title or the start of an id.",
            "rename": "pilot canvas rename <canvas> <title>: renames its file (its title is its name); an open canvas's window renames it.",
            "pin": "pilot canvas pin|unpin <canvas>: pins it first in the launcher's Canvases, or unpins it; the file is not written.",
            "duplicate": "pilot canvas duplicate <canvas>: a copy named \"<title> Copy\" with a new id; an open canvas is saved first.",
            "trash": "pilot canvas trash <canvas>: moves its file to the Trash (an open canvas's window closes first); answers where it went.",
            "open": "pilot canvas open <canvas>: opens its window, in a process of its own, or fronts it when it is open.",
            "close": "pilot canvas close <canvas>: saves it and closes its window.",
            "view": "pilot canvas view <canvas> [--zoom <0.1-30>] [--x <x> --y <y>] [--fit]: where its window looks: the canvas point at its top left and the zoom.",
            "add": "pilot canvas add <canvas> --kind rectangle|ellipse|diamond|line|arrow|text|picture --x <x> --y <y> [--width <w> --height <h>] [--x2 <x> --y2 <y>] [--text <words>] [--file <picture>] [--filled] [--colour <hex>]: one mark, as a tool would draw it.",
            "style": "pilot canvas style <canvas> [--look whiteboard|sketch|custom] [--ground <hex>] [--pattern none|dots|grid|lines] [--sketchy true|false]: how it is drawn; its marks never change.",
            "export": "pilot canvas export <canvas> --to <file.png>: the canvas as a PNG, every mark with a margin, after Allow.",
        ]
        register(ControlVerb("canvas", help: "Lists, makes, reads, renames, pins, duplicates and trashes canvases: the drawings Hyper+Space › New canvas makes.",
                             usage: "pilot canvas [list | new [--title <title>] | show <canvas> | rename <canvas> <title> | pin <canvas> | unpin <canvas> | duplicate <canvas> | trash <canvas> | open <canvas> | close <canvas> | view <canvas> … | add <canvas> --kind … | style <canvas> … | export <canvas> --to <file>]",
                             flags: [.init("title", help: "new only: the canvas's name")] + ControlCanvases.flags.map { .init($0.0, help: $0.1) },
                             schema: {
                                 .object(["subcommands": index, "rowKey": .string("id"), "rows": .object([
                                     "id": .string("the canvas's id, kept inside its file"), "title": .string("its file's name"),
                                     "path": .string("its file"), "edited": .string("ISO 8601"), "marks": .string("how many marks it holds"),
                                     "pinned": .string("first in the launcher's Canvases"), "open": .string("its window is open"),
                                     "problem": .string("why the file does not read; never opened or written"),
                                     "style": .string("show: look, ground, pattern, sketchy, picture"), "view": .string("show: the window's offset and zoom"),
                                 ])])
                             },
                             index: { .object(["subcommands": index]) },
                             detail: { word in detail[word == "unpin" ? "pin" : word] }) { call throws(ControlError) in
            let args = call.arguments()
            let word = args.positional.first ?? "list"
            let known: [String] = switch word {
            case "new": ["title"]
            case "view": ["zoom", "x", "y", "fit"]
            case "add": ["kind", "x", "y", "width", "height", "x2", "y2", "text", "filled", "colour", "file"]
            case "style": ["look", "ground", "pattern", "sketchy"]
            case "export": ["to"]
            default: []
            }
            if let refusal = ControlVerb.unknownFlag(args.flags, known: known, in: "pilot canvas \(word)") { throw refusal }
            @MainActor func target() throws(ControlError) -> CanvasStore.Entry { try app.entry(try args.word(1, "canvas (pilot canvas list lists them)")) }
            let store = app.store()
            switch word {
            case "list":
                return .array(app.entries().map { .object(app.row($0)) })
            case "new":
                let title = args.value("title")
                let made = try app.io("the canvas was not made") { try store.create(title: title, style: store.keptStyle()) }
                return .object(app.row(try app.entry(made.file.id)))
            case "show":
                return .object(try app.full(try target()))
            case "rename":
                let e = try target()
                let title = args.positional.dropFirst(2).joined(separator: " ")
                guard !title.trimmingCharacters(in: .whitespaces).isEmpty else { throw ControlError(.badRequest, "missing the new title") }
                let name = try app.io("\(e.title) was not renamed") { try CanvasStore.name(title) }
                if app.isOpen(e.id) {
                    guard await app.ask(e.id, .rename(title)) else { throw ControlError(.badValue, "\(e.title)'s window did not rename it") }
                } else {
                    _ = try app.io("\(e.title) was not renamed") { try store.rename(e, to: title) }
                }
                // Answered by the file renamed, never by its id: a copy may hold the same one.
                guard let renamed = store.entry(at: store.folder.appending(path: "\(name).\(CanvasFile.fileExtension)")) else {
                    throw ControlError(.badValue, "\(e.title) was renamed, then moved; pilot canvas list lists it")
                }
                return .object(app.row(renamed))
            case "pin", "unpin":
                let e = try target()
                // A pin goes by id: with a copy holding it too, it would pin both.
                let holders = store.list().filter { $0.id == e.id }
                guard holders.count == 1 else {
                    throw ControlError(.badValue, "\(holders.map(\.title).joined(separator: " and ")) hold one id, so a pin would take both: duplicate one, then trash it, to give it its own")
                }
                app.pins.set(e.id, word == "pin")
                return .object(app.row(e))
            case "duplicate":
                let e = try target()
                if app.isOpen(e.id) { _ = await app.ask(e.id, .save) }
                guard let now = store.entry(at: e.url) else { throw ControlError(.badValue, "\(e.title) moved while it saved; ask again") }
                let made = try app.io("\(e.title) was not duplicated") { try store.duplicate(now) }
                return .object(app.row(try app.entry(made.file.id)))
            case "trash":
                let asked = try target()
                let ask = ControlGate.Ask("Move “\(asked.title)” to the Trash", "the canvas file \(asked.url.lastPathComponent) leaves Pilot Canvases")
                return try await app.gate.allow(ask, peer: call.peer) { () throws(ControlError) in
                    // The file asked about, found again by its place after Allow: never another file holding its id.
                    guard let e = store.entry(at: asked.url), e.id == asked.id else {
                        throw ControlError(.badValue, "\(asked.title) changed while asking, so it was not moved")
                    }
                    if app.isOpen(e.id) { _ = await app.ask(e.id, .close) }
                    let went: URL
                    do { went = try await app.trash(e.url) } catch { throw ControlError(.badValue, "\(e.title) did not go to the Trash: \(error.localizedDescription)") }
                    // Its pin goes with it, unless a copy still holds its id.
                    if !store.list().contains(where: { $0.id == e.id }) { app.pins.set(e.id, false) }
                    var row = app.row(e)
                    row["trashed"] = .string(went.path(percentEncoded: false))
                    return .object(row)
                }
            case "open":
                let e = try target()
                try app.unshared(e)
                guard let open = app.open else { throw ControlError(.badValue, "this run opens no canvas windows") }
                try app.io("\(e.title) did not open") { try open(e) }
                return .object(app.row(e))
            case "close":
                let e = try target()
                guard app.isOpen(e.id) else { return .object(app.row(e)) }
                try app.unshared(e)
                guard await app.close(e.id) else { throw ControlError(.badValue, "\(e.title)'s window did not save, so it stays open") }
                // Its process ends just after answering.
                var row = app.row(try app.entry(at: e))
                row["open"] = .bool(false)
                return .object(row)
            case "view", "add", "style":
                let e = try target()
                try app.unshared(e)
                var request: [String: JSONValue] = ["do": .string(word)]
                for flag in known {
                    guard let value = args.value(flag) else { if args.has(flag) { request[flag] = .bool(true) }; continue }
                    request[flag] = Double(value).map(JSONValue.number) ?? (["true", "false"].contains(value) ? .bool(value == "true") : .string(value))
                }
                // A picture's file, named from where the caller stands.
                if let file = args.value("file") { request["file"] = .string(ExtensionTools.folder(file, cwd: call.cwd).path(percentEncoded: false)) }
                if app.isOpen(e.id) {
                    let answer = await app.answer(e.id, .raw(request))
                    guard answer?["ok"] as? Bool == true else {
                        throw ControlError(.badValue, "\(e.title)'s window did not take it" + ((answer?["error"] as? String).map { ": \($0)" } ?? ""))
                    }
                    // Saved at once, so show reads what the window shows.
                    _ = await app.ask(e.id, .save)
                } else {
                    // No window: this app is its one writer.
                    try app.io("\(e.title) was not changed") { try ControlCanvases.apply(request, to: e, in: store) }
                }
                return .object(try app.full(try app.entry(at: e)))
            case "export":
                let e = try target()
                let to = ExtensionTools.folder(try args.required("to"), cwd: call.cwd)
                guard to.pathExtension.lowercased() == "png" else { throw ControlError(.badValue, "export writes a .png file") }
                let ask = ControlGate.Ask("Export “\(e.title)” as a picture", "write \(to.path(percentEncoded: false))")
                return try await app.gate.allow(ask, peer: call.peer) { () throws(ControlError) in
                    if app.isOpen(e.id) { _ = await app.ask(e.id, .save) }
                    let file = try app.io("\(e.title) does not read") { try store.load(e.url) }
                    let job = Unchecked((file, CanvasRender.groundPicture(file.style, in: store)))
                    let png = await Task.detached(priority: .userInitiated) { () -> Data? in
                        let (file, ground) = job.value
                        return CanvasRender.picture(file, picture: ground, scale: 2).flatMap(CanvasRender.png)
                    }.value
                    guard let png else { throw ControlError(.badValue, "\(e.title) was not drawn") }
                    try app.io("\(to.lastPathComponent) was not written") { try png.write(to: to, options: .atomic) }
                    return .object(["id": .string(e.id), "exported": .string(to.path(percentEncoded: false)), "bytes": .number(Double(png.count))])
                }
            case let other: throw ControlError(.badValue, "no canvas \(other); subcommands: \(words.joined(separator: ", "))")
            }
        })
    }
}
