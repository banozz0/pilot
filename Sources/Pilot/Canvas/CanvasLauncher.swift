import AppKit
import PilotCore

/// The launcher's canvases (spec canvas T8, as SuperCmd keeps its two commands, ideas only): New canvas (`canvas.new`,
/// no default key) makes one in the kept style and opens its window; Canvases (`canvas.list`) lists them, pinned first,
/// then by last edit, Return opening one and ⌘K its actions. Found by "canvas", "whiteboard", "draw", "sketch",
/// "diagram" and "excalidraw".
@MainActor
enum CanvasLauncher {
    static let newID = "canvas.new"
    static let listID = "canvas.list"
    static let keywords = "canvas canvases whiteboard draw drawing sketch diagram excalidraw board"
    /// The store the rows' small pictures are read from, its folder worked out once: a row's redraw reads only its file.
    static let pictures = CanvasStore()
    /// The canvases the branch last listed, by id: the preview reads them rather than the folder again.
    private(set) static var listed: [String: CanvasStore.Entry] = [:]

    static func register(into registry: inout ActionRegistry) {
        do {
            try registry.register(Action(id: newID, label: "New canvas", module: .apps, keywords: keywords + " create new") { newCanvas() })
            try registry.register(Action(id: listID, label: "Canvases", module: .apps, keywords: keywords + " search open") { showList() })
        } catch { canvasLog.error("canvas actions: \(String(describing: error), privacy: .public)") }
    }

    /// A new canvas in the style kept for new ones, named by the date, its window opened.
    static func newCanvas() {
        let store = CanvasStore()
        do {
            let made = try store.create(style: store.keptStyle())
            try CanvasProcess.shared.open(try store.find(made.file.id))
        } catch {
            canvasLog.error("canvas: not made: \(error.localizedDescription, privacy: .public)")
            HUD.tip("No canvas: \(error.localizedDescription)")
        }
    }

    /// The launcher on its Canvases.
    static func showList() { PilotMenu.shared.open(branch: .canvases) }

    static func open(_ id: String, rename: Bool = false) {
        let store = CanvasStore()
        do { try CanvasProcess.shared.open(try store.find(id), rename: rename) } catch {
            HUD.tip("The canvas could not be opened: \(error.localizedDescription)")
        }
    }

    /// The Canvases branch: New canvas first, then a row per canvas.
    static func rows() -> [MenuEntry] {
        let pins = CanvasPins.shared
        let entries = pins.ordered(CanvasStore().list())
        listed = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let fresh = MenuEntry(title: "New canvas", target: .action(newID), home: .canvases, detail: "In the style you chose for new canvases", inSearch: false,
                              keywords: keywords)
        return [fresh] + entries.map { e in
            let when = e.edited.formatted(.relative(presentation: .named))
            return MenuEntry(title: e.title, target: .canvas(e.id), home: .canvases,
                             detail: pins.has(e.id) ? "Pinned · \(when)" : e.problem ?? when, inSearch: false, keywords: "canvas \(e.title)")
        }
    }

    /// A canvas's file, as Show in Finder reveals it.
    static func url(_ id: String) -> URL? { try? CanvasStore().find(id).url }

    /// Duplicates a canvas (its window saved first) and lists the copy.
    static func duplicate(_ id: String) async {
        if CanvasProcess.shared.isOpen(id) { _ = await CanvasProcess.shared.ask(id, .save) }
        let store = CanvasStore()
        do {
            let made = try store.duplicate(try store.find(id))
            HUD.tip("Duplicated as \(made.file.title)")
        } catch { HUD.tip("Not duplicated: \(error.localizedDescription)") }
    }

    /// Rename: its window, the name in its title bar taking the keyboard to be typed over.
    static func rename(_ id: String) {
        open(id, rename: true)
    }

    /// A pin goes by id: a canvas whose id a copy also holds is refused, as `pilot canvas pin` refuses it.
    static func pin(_ id: String) {
        do { _ = try CanvasStore().find(id) } catch { return HUD.tip("Not pinned: \(error.localizedDescription)") }
        let pins = CanvasPins.shared
        pins.set(id, !pins.has(id))
    }

    /// Moves a canvas's file to the Trash at once (its window closed first, after a save), as Finder's Move to Trash does;
    /// the Trash's Put Back undoes it.
    static func trash(_ id: String) async {
        let store = CanvasStore()
        guard let entry = try? store.find(id) else { return }
        // Its window saves and goes first; one that did not save keeps the file where it is.
        guard await CanvasProcess.shared.close(id) else { return HUD.tip("\(entry.title) could not be saved, so it was not moved to the Trash") }
        let pinned = CanvasPins.shared.has(id)
        do {
            let went = try await FileOps.systemTrash(entry.url)
            // Its preview stays for Put Back; its pin goes, as `find` found no copy holding its id.
            CanvasPins.shared.set(id, false)
            // Undo, as the notes' Move to Trash has (Sven, 2026-12-13): the file back where it was, its pin with it.
            HUD.tip("Moved “\(entry.title)” to the Trash", seconds: 6, action: .init(title: "Undo") {
                guard !FileManager.default.fileExists(atPath: entry.url.path(percentEncoded: false)),
                      (try? FileManager.default.moveItem(at: went, to: entry.url)) != nil else { return HUD.tip("\(entry.title) could not be put back. You can still find it in the Trash") }
                if pinned { CanvasPins.shared.set(id, true) }
            })
        } catch { HUD.tip("The canvas could not be moved to the Trash: \(error.localizedDescription)") }
    }
}
