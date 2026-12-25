import AppKit
import Observation
import OSLog
import PilotCore
import PilotTiler
import SwiftUI

let noteslog = Logger(subsystem: "dev.banozz.pilot", category: "notes")

/// The notes panel's state (card agent-bo-95423042): the notes on disk, the one open in the editor, the list while it has
/// the keyboard, Cmd+K's actions and the Trash confirm. Typing saves half a second after it stops; `flush` saves at once,
/// as hiding does. Scratch stays empty: the first words typed in it become a note of their own (Sven 2026-10-15).
@Observable @MainActor
final class NotesModel {
    @ObservationIgnored let store: NoteStore
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private var dirty = false
    /// True while a note's text is put in the editor, which is no edit.
    @ObservationIgnored private var loading = false
    /// The open note's editors, the panel's and the Notes page's, for Cmd+K's formats and Rename, which act on the one in
    /// the key window (each format bar holds its own editor).
    @ObservationIgnored let editor = NotesEditorHandle()
    /// Where Copy as Markdown puts a note, and how a done action says so; tests swap both.
    @ObservationIgnored var pasteboard = NSPasteboard.general
    @ObservationIgnored var tip: @MainActor (String) -> Void = { HUD.tip($0) }
    /// A tip with Undo, after Move to Trash; tests and the pilot command show none.
    @ObservationIgnored var undoTip: @MainActor (String, @escaping @MainActor () -> Void) -> Void = { text, undo in
        HUD.tip(text, seconds: 6, action: .init(title: "Undo", run: undo))
    }
    /// Pin on screen (Sven, Q317): whether the panel is the key window, so Cmd+K offers it, and its switch. Only the
    /// panel's own model (NotesPanel.currentModel) is wired to them, so a model made anywhere else never shows the panel.
    @ObservationIgnored var panelIsKey: @MainActor () -> Bool = { false }
    @ObservationIgnored var toggleOnScreen: @MainActor () -> Void = {}

    private(set) var notes: [Note] = []
    /// Kept in the defaults, so the Notes page opens on it after Pilot quits and starts again (the panel opens on Scratch).
    private(set) var current = NoteStore.scratch {
        didSet { defaults.set(current, forKey: Self.lastKey) }
    }
    private static let lastKey = "notes.last"
    /// When the panel last hid, in the defaults, so a relaunch inside the reopen window still lands on the note.
    private static let leftAtKey = "notes.leftAt"
    /// The notes panel is pinned on screen: NotesPanel's state, held here for its head's button.
    var pinnedOnScreen = false
    /// Tiled beside the windows (NotesPanel.tiled): the head's tile button shows it.
    var tiledOnScreen = false
    /// A window the tiler lays out (NotesPanel.windowed): the head's Tile button shows it.
    var windowOnScreen = false

    /// The panel hid at `date` on the open note.
    func left(at date: Date) { defaults.set(date, forKey: Self.leftAtKey) }

    /// The note the notes key opens the panel on at `now` (NotesReopen): the one left, when it was left at most
    /// `minutes` ago and is still in the folder (read by `reload` first), else Scratch.
    func reopening(now: Date, minutes: Int) -> String {
        NotesReopen.note(last: current, leftAt: defaults.object(forKey: Self.leftAtKey) as? Date, now: now, minutes: minutes,
                         exists: { id in notes.contains { $0.id == id } })
    }
    /// The open note's text as the editor has it.
    var text = "" {
        didSet { if text != oldValue, !loading { edited() } }
    }
    /// Escape in the note hands the keyboard to the list (Q115, Sven 2026-10-15): ↑↓ move `selection`, which the note
    /// pane previews, Return opens it and gives the editor the keyboard back, Escape hides the panel.
    private(set) var listFocused = false
    /// The list's highlighted note while it has the keyboard.
    private(set) var selection: String?
    /// The list's filter, typed in its field while the list has the keyboard; a new word highlights the best match.
    var query = "" {
        didSet { if query != oldValue { selection = rows.first?.id } }
    }
    /// The field's words, set only by typing, so a field losing focus never changes what the list shows.
    var queryField: String {
        get { query }
        set { if listFocused, newValue != query { query = newValue } }
    }
    /// The notes' Trash shows in the list's place (the panel's drawer, the Notes page's list): its notes, each with
    /// Restore and Delete forever, and Empty Trash (Sven, 2026-12-13).
    /// The Trash's notes, newest first, read when it opens and after each change; nil while the list shows.
    private(set) var trashShown: [TrashedNote]?
    var showingTrash: Bool { trashShown != nil }
    /// Empty Trash asked; its second press deletes them for good.
    var confirmingEmpty = false
    /// The last note Move to Trash took, by its name in the Trash: Cmd+Z in the list and the tip's Undo bring it back.
    private(set) var lastTrashed: String?
    /// Cmd+K's actions on the open note (the highlighted one while the list has the keyboard); nil while closed.
    private(set) var actions: NoteActions?
    /// The format bar's Aa styles open (NotesStylesMenu); Escape closes them first.
    var styling = false
    /// The format bar's link field open (NotesLinkField, Cmd+K's Edit link); Escape closes it first.
    var linking = false
    /// A failed read or write, shown in the panel.
    private(set) var problem: String?

    @ObservationIgnored private let defaults: UserDefaults

    init(store: NoteStore, defaults: UserDefaults = .pilot()) {
        self.store = store
        self.defaults = defaults
        current = defaults.string(forKey: Self.lastKey) ?? NoteStore.scratch
    }

    var note: Note? { notes.first { $0.id == current } }
    var groups: [Notes.Group] { Notes.groups(notes, now: .now) }
    /// The list's rows in order: the groups' notes (Scratch, Pinned, Today, …), or with a filter typed the matches:
    /// titles best first, then notes with the words in their text, whose row shows the line that matched.
    var rows: [Note] {
        query.isEmpty ? groups.flatMap(\.notes) : Notes.search(notes, query: query)
    }
    /// The highlighted note while the list has the keyboard, which the note pane previews read-only.
    var selectedNote: Note? {
        guard listFocused, let selection else { return nil }
        return notes.first { $0.id == selection }
    }

    /// The list shows and has the keyboard.
    /// The highlighted note the list shows behind it, when it is not the open one.
    var previewNote: Note? { listFocused ? selectedNote.flatMap { $0.id == current ? nil : $0 } : nil }

    /// The open note is a note with no words in it: the panel offers to delete it, and Cmd+Backspace deletes it with no
    /// question (Sven 2026-10-15). Never Scratch, which is always empty.
    var isEmptyNote: Bool {
        note?.isScratch == false && text.allSatisfy(\.isWhitespace)
    }

    /// Reads the folder again, staying on the open note, or Scratch when it is gone. Words left in Scratch (the old
    /// Scratch, a line the menu or the pilot command added) move to a note of their own first.
    func reload() {
        attempt("read the note") {
            if let moved = try store.moveScratch() { noteslog.notice("notes: Scratch's words moved to \(moved.id, privacy: .public)") }
            notes = try store.load()
            open(notes.contains { $0.id == current } ? current : NoteStore.scratch)
        }
    }

    func open(_ id: String) {
        flush()
        guard let note = notes.first(where: { $0.id == id }) else { return }
        current = id
        // Loading a note is not an edit.
        loading = true
        text = note.text
        loading = false
        pendingSave?.cancel()
        dirty = false
        leaveList()
        actions = nil
    }

    /// Escape in the note: the list takes the keyboard on the open note, unfiltered.
    func focusList() {
        flush()
        listFocused = true
        query = ""
        selection = current
    }

    /// The editor has the keyboard again; the list forgets its filter.
    func leaveList() {
        listFocused = false
        closeTrash()
        query = ""
        selection = nil
    }

    /// ↑ or ↓ while the list has the keyboard: the row `by` on from the highlighted one, stopping at either end.
    func stepList(_ by: Int) {
        let list = rows
        guard listFocused, !list.isEmpty else { return }
        let at = list.firstIndex { $0.id == selection }.map { min(max($0 + by, 0), list.count - 1) } ?? 0
        selection = list[at].id
    }

    /// Return in the list: the highlighted note opens and the editor takes the keyboard.
    func openSelection() {
        if let id = selectedNote?.id { open(id) } else { leaveList() }
    }

    /// What a panel key asks (NotesKey), short of hiding, which is the panel's.
    func perform(_ key: NotesKey) {
        switch key {
        case .hide: break
        case .list: focusList()
        case .open: openSelection()
        case .step(let by): stepList(by)
        case .new: new()
        case .pin: togglePin()
        case .pinOnScreen:
            actions = nil
            toggleOnScreen()
        case .trash:
            // From the list, the highlighted note, the list staying on its neighbour.
            if listFocused, let id = selectedNote?.id { trash(id) } else { trashOpen() }
        case .undoTrash: undoTrash()
        case .closeTrash: closeTrash()
        // A press that just closed them (on the head's Actions) leaves them closed.
        case .actions: actions == nil && !NotesPopoverWatch.closingPress ? openActions() : (actions = nil)
        case .closeActions: actions = nil
        case .closePopover: styling = false; linking = false
        case .stepActions(let by): stepActions(by)
        case .runAction: runAction()
        case .filterActions(let typed): filterActions(typed)
        case .held: break
        }
    }

    // MARK: Cmd+K

    /// Cmd+K: the actions on the open note, or the highlighted one while the list has the keyboard; the formats only on
    /// the note being written in; Pin on screen only in the panel.
    func openActions() {
        guard let target = selectedNote ?? note else { return }
        actions = NoteActions(note: target.id, title: target.title,
                              choices: NoteAction.choices(for: target, writing: selectedNote == nil, onScreen: panelIsKey() ? pinnedOnScreen : nil))
    }

    func stepActions(_ by: Int) {
        guard let menu = actions, !menu.visible.isEmpty else { return }
        actions?.index = min(max(menu.index + by, 0), menu.visible.count - 1)
    }

    /// A key typed while Cmd+K is open: its search, a character added or (nil, Backspace) the last one taken off; the
    /// first match is highlighted.
    func filterActions(_ typed: String?) {
        guard var menu = actions else { return }
        if let typed { menu.query += typed } else if !menu.query.isEmpty { menu.query.removeLast() }
        menu.index = 0
        actions = menu
    }

    /// Runs the highlighted action (or `at`, a clicked row) and closes the list.
    func runAction(at: Int? = nil) {
        guard let menu = actions else { return }
        let index = at ?? menu.index
        guard menu.visible.indices.contains(index) else { return }
        actions = nil
        run(menu.visible[index], on: menu.note)
    }

    func run(_ action: NoteAction, on id: String) {
        guard let target = notes.first(where: { $0.id == id }) else { return }
        let words = id == current ? text : target.text
        switch action {
        case .pin, .unpin: pin(id, action == .pin)
        case .screen: toggleOnScreen()
        case .rename:
            if id != current { open(id) } else { leaveList() }
            editor.selectTitle(of: text)
        case .duplicate:
            attempt("duplicate the note") { open(try create(text: NoteAction.copied(words)).id) }
        case .copy:
            pasteboard.clearContents()
            pasteboard.setString(words, forType: .string)
            tip("Copied “\(target.title)” as Markdown")
        case .reveal:
            flush()
            reveal(id)
        case .new: new()
        case .trash: trash(id)
        case .format(let format): editor.apply(format)
        case .editLink:
            // On the link the caret is in, its words picked so the field opens over them.
            editor.view?.pickLink()
            linking = true
        }
    }

    func new() {
        attempt("create the note") { open(try create().id) }
    }

    /// A new note holding `text`, read into the list but not opened: New note's work, which the pilot command asks for
    /// too (CLI W12).
    @discardableResult
    func create(text: String = "") throws -> Note {
        flush()
        let note = try store.create(text: text)
        notes = try store.load()
        return note
    }

    /// Cmd+Shift+P (Q317, 2026-11-21, gave Cmd+P to Pin on screen): pins or unpins the open note, the highlighted one
    /// while the list has the keyboard, or the one Cmd+K is open on (it closes). Scratch says it stays, rather than do
    /// nothing (Sven, 2026-11-21).
    func togglePin() {
        let id = actions?.note ?? selectedNote?.id ?? current
        actions = nil
        guard let note = notes.first(where: { $0.id == id }) else { return }
        guard !note.isScratch else { return tip(NotesText.scratchUnpinned) }
        pin(note.id, !note.pinned)
    }

    /// Pins or unpins any note, the open one or not (the Notes page's rows); Scratch is never pinned.
    func pin(_ id: String, _ on: Bool) { attempt("pin the note") { try setPin(id, on) } }

    /// Pin's work, throwing for the pilot command (CLI W12).
    func setPin(_ id: String, _ on: Bool) throws {
        guard id != NoteStore.scratch else { return }
        flush()
        try store.setPinned(id, on)
        notes = try store.load()
    }

    /// The menu's "note …" and the pilot command's append: `line` on the end of Scratch, which then moves to a note of
    /// its own (what is typed saved first). Answers that note's id.
    @discardableResult
    func appendToScratch(_ line: String) throws -> String {
        flush()
        try store.appendToScratch(line)
        let moved = try store.moveScratch()
        notes = try store.load()
        if current == NoteStore.scratch { open(NoteStore.scratch) }
        return moved?.id ?? NoteStore.scratch
    }

    /// Cmd+Backspace and Move to Trash on the open note: it goes to the Trash at once, no question (Sven, 2026-12-13).
    func trashOpen() {
        guard note?.isScratch == false else { return }
        trash(current)
    }

    func reveal(_ id: String) { NSWorkspace.shared.activateFileViewerSelecting([store.folder.appending(path: id)]) }

    /// Moves a note to the notes' Trash at once (never Scratch), with a tip whose Undo brings it back; the open one gives
    /// way to Scratch.
    func trash(_ id: String) {
        let title = notes.first { $0.id == id }?.title ?? id
        attempt("trash the note") {
            guard let name = try moveToTrash(id) else { return }
            undoTip("Moved “\(title)” to the Trash") { [weak self] in self?.restore(name, open: true) }
        }
    }

    /// Trash's work, throwing for the pilot command (CLI W12): its name in the Trash, nil for Scratch. The list, when it
    /// has the keyboard, keeps it on the row where the note was.
    @discardableResult
    func moveToTrash(_ id: String) throws -> String? {
        guard id != NoteStore.scratch else { return nil }
        if id == current {
            // Its pending save would write it back beside its trashed copy.
            pendingSave?.cancel()
            dirty = false
        } else {
            flush()
        }
        let listed = listFocused, at = rows.firstIndex { $0.id == id }
        guard let name = try store.trash(id) else { return nil }
        lastTrashed = name
        notes = try store.load()
        if id == current { open(NoteStore.scratch) }
        if listed {
            listFocused = true
            let list = rows
            selection = list.isEmpty ? nil : list[min(at ?? 0, list.count - 1)].id
        }
        if showingTrash { try readTrash() }
        noteslog.notice("notes: moved \(id, privacy: .public) to the Trash as \(name, privacy: .public)")
        return name
    }

    /// Cmd+Z in the list: the last note Move to Trash took comes back and opens.
    func undoTrash() {
        guard let name = lastTrashed else { return }
        lastTrashed = nil
        restore(name, open: true)
    }

    /// Restore in the Trash, or Undo: the note back under its name (a free one when that is taken), pinned again when it
    /// was; `open` opens it.
    func restore(_ trashID: String, open: Bool = false) { attempt("restore the note") { try restoreFromTrash(trashID, open: open) } }

    /// Restore's work, throwing for the pilot command: the note's id in the folder.
    @discardableResult
    func restoreFromTrash(_ trashID: String, open opening: Bool = false) throws -> String {
        flush()
        let id = try store.restore(trashID)
        notes = try store.load()
        if showingTrash { try readTrash() }
        if opening { open(id) }
        noteslog.notice("notes: restored \(trashID, privacy: .public) as \(id, privacy: .public)")
        return id
    }

    /// Delete forever on a trashed note.
    func deleteForever(_ trashID: String) {
        attempt("delete the note") {
            try store.deleteForever(trashID)
            try readTrash()
        }
    }

    /// Empty Trash's first press asks (it is for good); the second empties it.
    func emptyTrash() {
        guard confirmingEmpty else { return confirmingEmpty = true }
        attempt("empty the Trash") {
            let gone = try store.emptyTrash()
            confirmingEmpty = false
            try readTrash()
            noteslog.notice("notes: emptied the Trash, \(gone) notes")
        }
    }

    /// The Trash in the list's place.
    func openTrash() {
        attempt("read the Trash") {
            try readTrash()
        }
    }

    /// The list again in the Trash's place.
    func closeTrash() {
        trashShown = nil
        confirmingEmpty = false
    }

    /// The Trash read again.
    private func readTrash() throws { trashShown = try store.trashed() }

    /// Writes the open note now if it changed; a new first line renames its file. Only that note changes in the list:
    /// the folder is read again on show, not on every pause in typing.
    func flush() {
        pendingSave?.cancel()
        guard dirty else { return }
        dirty = false
        attempt("save the note") {
            let id = try store.save(current, text: text)
            if let i = notes.firstIndex(where: { $0.id == current }) {
                notes[i] = Note(id: id, text: text, edited: .now, pinned: notes[i].pinned)
            }
            current = id
        }
    }

    /// The pilot command's write (CLI W12): what is typed is saved first, then `text` replaces the note's on disk, the
    /// open one followed when a new first line renames it. Answers the id it is saved under.
    func write(_ id: String, text: String) throws -> String {
        flush()
        let saved = try store.save(id, text: text)
        if id == current { current = saved }
        reload()
        return saved
    }

    private func edited() {
        if current == NoteStore.scratch, !Notes.isBlankScratch(text) { return promoteScratch() }
        dirty = true
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// The first words typed in Scratch: they become a new note, written at once, which the editor stays on with the
    /// caret where it was; Scratch is left empty for next time. Anything another app wrote into Scratch.md while it sat
    /// open moves to a note of its own first, never written over; the editor leaves Scratch the moment its note exists,
    /// so a failed write after that never makes a second note.
    private func promoteScratch() {
        attempt("save the note") {
            pendingSave?.cancel()
            if let moved = try store.moveScratch() { noteslog.notice("notes: words written into Scratch elsewhere moved to \(moved.id, privacy: .public)") }
            let note = try store.create(text: text)
            current = note.id
            dirty = false
            notes = try store.load()
            noteslog.notice("notes: Scratch typed into, now \(note.id, privacy: .public)")
        }
    }

    private func attempt(_ what: String, _ body: () throws -> Void) {
        do { try body(); problem = nil } catch {
            problem = "Could not \(what): \(error.localizedDescription)"
            noteslog.error("notes \(what): \(String(describing: error), privacy: .public)")
        }
    }
}

/// The notes panel's look (Sven, 2026-12-10, `pilot set notes.look`): the theme's, on Look's Glass where it is on, or a
/// solid fill, the style's own panel face or a colour picked (`notes.solidColour`).
enum NotesLook: String, CaseIterable, Sendable {
    case theme, solid

    var title: String { self == .theme ? "Follow theme" : "Solid" }

    @MainActor static var current: NotesLook { PilotSettings.live?.notesLook ?? .theme }
}

/// A solid note's picked colour: over its face, and its words, placeholder, caret and head's glyphs in the white or
/// near-black that reads on it (StyleTokens.filled, Sven 2026-12-10), its popovers filled with it too. It follows the
/// setting as it changes (a colour well's drag redraws it, no panel built again, and the editor stays the same view);
/// nothing changes at Follow theme or the theme's colour, where the style's own face and ink show.
private struct NotesSolid: ViewModifier {
    @Environment(\.style) private var style

    func body(content: Content) -> some View {
        let fill = Self.fill
        content.style(fill.map(style.filled) ?? style).background { if let fill { Color(hex: fill) } }
    }

    @MainActor private static var fill: UInt32? {
        guard let settings = PilotSettings.live, settings.notesLook == .solid, case .custom(let rgb) = settings.notesSolidColour else { return nil }
        return rgb
    }
}

/// Where an unpinned tiled note belongs (Sven, build 3649): the workspace its screen showed when it was tiled, as a
/// tiled window does. A pinned one shows on every workspace, tiled or floating.
struct NotesTileHome: Equatable {
    let workspace: String
    /// The screen's name, as the tiler's monitors and the held column name it.
    let monitor: String

    /// What the note does when `monitor` comes to show `workspace`.
    enum Move: Equatable { case park, unpark, stay }

    /// Another workspace on its screen parks it (hidden, its column freed); its own again shows it; a pinned one, or
    /// another screen's switch, leaves it as it is.
    func move(shown workspace: String, on monitor: String, pinned: Bool, parked: Bool) -> Move {
        guard monitor == self.monitor, !pinned else { return .stay }
        if workspace == self.workspace { return parked ? .unpark : .stay }
        return parked ? .stay : .park
    }

    /// Where a note docked on `screen` now belongs: the workspace the tiler shows there; nil with no tiler.
    @MainActor static func on(_ screen: NSScreen?) -> NotesTileHome? {
        guard let name = screen?.localizedName,
              let shown = Engine.shared?.observers.tiler.perMonitor.first(where: { $0.monitorName == name }) else { return nil }
        return NotesTileHome(workspace: shown.workspace, monitor: name)
    }
}

/// Hyper+Shift+W: the notes panel, floating over every workspace and full-screen app; it keeps its size and place.
@MainActor
final class NotesPanel {
    static let shared = NotesPanel()
    static let toggleID = "notes.toggle"
    static let defaultSize = CGSize(width: 760, height: 480)
    static let minSize = CGSize(width: 520, height: 320)
    /// A tile's least: the tiler may split a workspace finer than a floating note's least.
    static let tileMinSize = CGSize(width: 280, height: 200)
    /// Over full-screen apps and every workspace; the passing HUDs sit above it (HUD.level).
    static let level = NSWindow.Level.popUpMenu

    /// Pinned on screen it floats over other windows rather than over menus, so the Hyper+Space menu and context menus
    /// still open above it.
    static let pinnedLevel = NSWindow.Level.floating
    static let pinID = "notes.pin"
    static let tileID = "notes.tile"

    private var model: NotesModel?
    private var panel: KeyPanel?
    private var keyMonitor: Any?
    private var clickMonitors: [Any] = []
    private var resignObserver: Any?
    /// The pinned panel's keyboard rule, while the panel is up.
    private var keyboard: PinnedKeyboard?
    /// Where a press outside the panel went down, in screen points; nil while none is held.
    private var outsideDown: CGPoint?
    /// A look at a held press is waiting (resigned): one at a time.
    private var awaitingRelease = false
    /// The panel's clock: the reopen window is measured on it.
    var now: () -> Date = { .now }
    /// When the Trash was last purged (purgeTrash).
    private var purged: Date?

    /// The folder the Notes page picked, else Pilot's own.
    var folder: URL { NotesFolder.folder(Engine.shared?.settings.notesFolder) }

    static func register(into registry: inout ActionRegistry) {
        do {
            try registry.register(Action(id: toggleID, label: "Quick notes", module: .apps, defaultKey: Key("n", .shift), tier: .v1) {
                NotesPanel.shared.toggle()
            })
            try registry.register(Action(id: pinID, label: "Pin quick notes", module: .apps, defaultKey: nil, tier: .v1) {
                DispatchQueue.main.async { NotesPanel.shared.togglePinned() }
            })
            try registry.register(Action(id: tileID, label: "Tile quick notes", module: .apps, defaultKey: nil, tier: .v1) {
                DispatchQueue.main.async { NotesPanel.shared.toggleWindow() }
            })
        } catch { noteslog.error("notes actions: \(String(describing: error), privacy: .public)") }
    }

    var isShown: Bool { panel?.isVisible == true }
    /// The panel has the keyboard: Cmd+K there offers Pin on screen.
    var isKey: Bool { panel?.isKeyWindow == true }

    /// Pinned on screen (Sven, build 2363): the panel stays open on a click outside or another app taking the
    /// keyboard, floats over other windows, and is moved and sized as ever, its frame kept; Escape still hides it. Once
    /// another app has the keyboard it takes it again only on a press in it or its key (PinnedKeyboard).
    /// A setting (`pilot get|set notes.pinned`), so it outlasts a relaunch.
    var pinned: Bool { Engine.shared?.settings.notesPinned ?? false }

    /// Tiled (Sven, 2026-12-10): docked as the right quarter of its screen, full height, beside the tiled windows rather
    /// than over them, its column held free in the tiler's right gap while it shows (PilotBlock.notesColumn). It stays as
    /// a pinned panel does, is neither moved nor sized by hand, and floating again opens it at its floating frame, which
    /// a tiled panel never saves over. Unpinned it belongs to the workspace it was tiled on (NotesTileHome, build 3649).
    /// `pilot get|set notes.tiled`.
    var tiled: Bool { Engine.shared?.settings.notesTiled ?? false }
    /// The shown panel is docked; its frame is the column's, not the floating one.
    private var docked = false
    /// The column the shown docked panel holds in the tiler's right gap.
    private var column: PilotBlock.BarInset?
    /// Pinned or tiled: a click outside or another app taking the keyboard leaves it up.
    private var stays: Bool { pinned || docked || tiling }

    /// A tile (Sven, build 3737): the note is a window Pilot's tiler lays out on the workspace it opened on, as any
    /// app's window: it takes a slot, the workspace binds move it, it swaps and resizes with the others, and it goes and
    /// comes with its workspace. It activates Pilot when used, so the tiler's focus is on it. Pin and the side column
    /// float over or beside every workspace, so a tile is neither: Tile turns both off, and Pin or the side column turns
    /// Tile off (Sven to test, spec P109). `pilot get|set notes.window`.
    var windowed: Bool { Engine.shared?.settings.notesWindow ?? false }
    /// The shown panel is a tile; its frame is the tiler's, never kept as the floating one.
    private var tiling = false
    /// The shown panel floats: moved and sized by hand, its frame kept.
    private var floating: Bool { !docked && !tiling }

    /// Tiles the note among the windows, or floats it again: the head's Tile button and "Tile quick notes".
    func toggleWindow() {
        Engine.shared?.settings.notesWindow.toggle()
        windowChanged()
    }

    /// The setting changed: on, Pin and the side column go off; a shown panel is built again as a tile or floating.
    func windowChanged() {
        if windowed, let settings = Engine.shared?.settings {
            if settings.notesPinned { settings.notesPinned = false }
            if settings.notesTiled { settings.notesTiled = false }
        }
        syncHead()
        rebuildIfStale("a tile", windowed)
    }

    /// Pin or the side column came on: a tile floats again (windowChanged's rule, the other way).
    private func leaveTile() {
        guard windowed, let settings = Engine.shared?.settings else { return }
        settings.notesWindow = false
    }

    /// The head's pin, side column and Tile buttons show the settings.
    private func syncHead() {
        model?.pinnedOnScreen = pinned
        model?.tiledOnScreen = tiled
        model?.windowOnScreen = windowed
    }

    /// A shown panel built for another placement than the settings' is built again in theirs. Nothing in the settings
    /// process, which shows no panel.
    private func rebuildIfStale(_ mode: String, _ on: Bool) {
        guard !PilotFolder.readOnly, isShown, docked != tiled || tiling != windowed else { return }
        noteslog.notice("notes panel \(on ? mode : "floating", privacy: .public)")
        rebuild()
    }
    /// The workspace the docked panel belongs to while unpinned.
    private var home: NotesTileHome?
    /// Hidden by a switch off its home workspace, to show again on it.
    private var parked = false

    /// A screen came to show `workspace` (TilerService.onWorkspaceShown): an unpinned tiled note off its own workspace
    /// hides and frees its column, as the tiler hides that workspace's windows, and shows again on its return.
    func workspaceShown(_ workspace: String, on monitor: String) {
        guard let home else { return }
        switch home.move(shown: workspace, on: monitor, pinned: pinned, parked: parked) {
        case .park:
            noteslog.notice("notes panel: workspace \(workspace, privacy: .public) shown, the tiled note waits on \(home.workspace, privacy: .public)")
            hide()
            (self.home, parked) = (home, true)
        case .unpark:
            show(note: model?.current)
            // Back with its workspace, as a window comes back: the keyboard stays with the window the switch focused,
            // handed back as a press in another app hands it (PinnedKeyboard), until a press in the note.
            guard let panel else { return }
            PinnedKeyboard.lost(panel, pinned: true, to: .otherApp)
            panel.orderOut(nil)
            panel.orderFront(nil)
        case .stay: break
        }
    }

    /// Tiles or floats the panel, shown or not: the head's button.
    func toggleTiled() {
        Engine.shared?.settings.notesTiled.toggle()
        tiledChanged()
    }

    /// The setting changed: a shown panel is built again, docked or at its floating frame. Nothing in the settings
    /// process, which shows no panel.
    func tiledChanged() {
        if tiled { leaveTile() }
        syncHead()
        // A parked note was tiled; floating, it waits on no workspace.
        if !tiled, parked { (home, parked) = (nil, false) }
        rebuildIfStale("tiled", tiled)
    }

    /// The look changed (NotesLook): a shown panel is built again in it.
    func lookChanged() {
        guard !PilotFolder.readOnly, isShown else { return }
        rebuild()
    }

    /// The shown panel built again on the same note, a tiled one's column kept, so the windows beside it never move.
    private func rebuild() {
        let note = model?.current
        hide(keepColumn: true)
        show(note: note)
    }

    /// Pins or unpins the panel, shown or not.
    func setPinned(_ on: Bool) {
        Engine.shared?.settings.notesPinned = on
        pinnedChanged()
    }

    /// The setting changed: the shown panel takes its level and its head's pin follows.
    func pinnedChanged() {
        let on = pinned
        // A tile pinned floats again, over every workspace.
        if on { leaveTile() }
        syncHead()
        rebuildIfStale("pinned", on)
        panel?.level = level
        if !on, let panel { PinnedKeyboard.takes(panel) }
        // Unpinned, a tiled note belongs to the workspace it is on now; pinned, a parked one shows on this one too.
        if !on, docked { home = .on(panel?.screen) }
        if on, parked { show(note: model?.current) }
        noteslog.notice("notes panel \(on ? "pinned" : "unpinned", privacy: .public)")
    }

    /// Docked it sits with the windows; pinned it floats over them; else over menus too.
    private var level: NSWindow.Level { docked || tiling ? .normal : pinned ? Self.pinnedLevel : Self.level }

    /// The pin button and the "Pin quick notes" action, which shows the panel pinned when it is hidden.
    func togglePinned() {
        guard isShown else {
            setPinned(true)
            // pinnedChanged has shown a parked note already.
            return isShown ? () : show()
        }
        setPinned(!pinned)
    }

    /// After the tap callback returns: reading the folder is too slow for it. A pinned panel another window has the
    /// keyboard over takes it back rather than hiding.
    func toggle() {
        DispatchQueue.main.async {
            if self.isShown, self.stays, let panel = self.panel, !panel.isKeyWindow {
                PinnedKeyboard.takes(panel)
                return self.tiling ? WindowFocus.bringForward() : panel.makeKeyAndOrderFront(nil)
            }
            self.isShown ? self.hide() : self.show()
        }
    }

    /// Shows the panel on `note`; the key (no note) on the note left within the reopen window, else on Scratch, empty
    /// and ready to type in (Sven 2026-10-15: the key opens Scratch; 2026-11-12: unless he was just on a note).
    func show(note: String? = nil) {
        MemoryLog.used(.notes)
        let model = currentModel()
        purgeTrash(model)
        model.reload()
        parked = false
        let id = note ?? model.reopening(now: now(), minutes: Engine.shared?.settings.notesReopenMinutes ?? NotesReopen.standard)
        model.open(id)
        syncHead()
        if panel == nil { panel = makePanel(model) }
        guard let panel else { return }
        PinnedKeyboard.takes(panel)
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        // The list's field keeps the keyboard only while the list has it; otherwise the editor has it.
        // Cmd+K's search is the model's own (its keys typed through NotesKey), so the field never takes the keyboard from it.
        keyMonitor = HUD.showSearchPanel(panel, handle: { [weak self] in self?.handle($0, $1, $2) == true },
                                         keepsSearch: { [weak model] in model?.listFocused == true && model?.actions == nil }, onlyPanel: true,
                                         log: { noteslog.debug("notes panel: \($0, privacy: .public)") })
        watchClicks()
        watchKeyboard(panel)
        keyboard?.stop()
        // A tile is a window like any other: the keyboard goes where the tiler's focus does, never refused.
        keyboard = PinnedKeyboard(panel) { [weak self] in self?.pinned == true || self?.docked == true }
        // A tile takes the front for Pilot, so the tiler's focus (and its workspace binds) are on the note, and the tiler
        // lays it out at once: Pilot's own window posts no created event while another app stays in front.
        if tiling {
            WindowFocus.bringForward()
            TilerOwnWindows.shown()
        }
        noteslog.notice("notes panel shown on \(model.current, privacy: .public), \(model.notes.count) notes\(self.pinned ? ", pinned" : "", privacy: .public)\(self.docked ? ", tiled" : "", privacy: .public)\(self.tiling ? ", a tile" : "", privacy: .public)")
    }

    /// Shows the panel on a new note, as its own New note makes one: the desktop's Hyper + right-click › New note.
    func showNew() {
        show()
        model?.new()
    }

    /// Saves, then hides; the model stays, so the next show lands on the same note. The panel itself goes, as the menu's
    /// and the clipboard's do, so the next show is built in the Look of that moment (the style, the theme, the glass).
    func hide(keepColumn: Bool = false) {
        model?.flush()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        clickMonitors.forEach(NSEvent.removeMonitor)
        clickMonitors = []
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        awaitingRelease = false
        if let model {
            model.leaveList()
            model.left(at: now())
            model.editor.keepPlace(in: panel, text: model.text)
        }
        dropPanel(keepColumn: keepColumn)
        noteslog.notice("notes panel hidden")
    }

    /// Keeps a floating panel's size and place under its name for the next one, then lets it go; a docked one frees its
    /// column.
    private func dropPanel(keepColumn: Bool = false) {
        keyboard?.stop()
        keyboard = nil
        guard let panel else { return }
        if floating { panel.saveFrame(usingName: Self.frameName) }
        panel.setFrameAutosaveName("")
        panel.orderOut(nil)
        self.panel = nil
        docked = false
        tiling = false
        (home, parked) = (nil, false)
        if !keepColumn { holdColumn(nil) }
    }

    /// The menu's "note …": the line goes on the end of Scratch without showing the panel.
    func append(_ line: String) {
        do {
            try currentModel().appendToScratch(line)
            HUD.tip("Saved as a note")
            noteslog.notice("notes: saved \(line.count) characters as a note")
        } catch {
            HUD.tip("Could not save the note.")
            noteslog.error("notes append: \(String(describing: error), privacy: .public)")
        }
    }

    /// The menu's Move to Trash on a note (notes round 2): the shared model moves it at once, with Undo's tip, so the
    /// panel and the Notes page drop it too. Scratch never goes.
    func trash(_ id: String) {
        guard id != NoteStore.scratch else { return HUD.tip("Scratch stays: clear it instead.") }
        let model = currentModel()
        model.reload()
        model.trash(id)
    }

    /// Deletes for good the notes trashed `NoteTrash.days` days ago or more: the main app's, at the panel's first show
    /// and then at most once a day, never the settings process's.
    private func purgeTrash(_ model: NotesModel) {
        guard !PilotFolder.readOnly, purged.map({ now().timeIntervalSince($0) >= 86_400 }) ?? true else { return }
        purged = now()
        do {
            let gone = try model.store.purgeTrash()
            if gone > 0 { noteslog.notice("notes: \(gone) notes past \(NoteTrash.days) days left the Trash for good") }
        } catch { noteslog.error("notes trash purge: \(String(describing: error), privacy: .public)") }
    }

    /// The note a file path names: a .md file straight in the notes folder.
    func noteID(_ path: String) -> String? {
        let url = URL(fileURLWithPath: path)
        guard url.pathExtension.lowercased() == "md", NotesFolder.same(url.deletingLastPathComponent(), folder) else { return nil }
        return url.lastPathComponent
    }

    /// The menu's Notes branch reads the folder each time it opens.
    func notes() -> [Note] {
        welcomeOnce()
        return (try? NoteStore(folder: folder).load()) ?? []
    }

    /// The first time the notes are read, the welcome note goes in when the folder holds none (Q529); never again, so a
    /// welcome sent to the Trash stays gone and a folder already holding notes never gets one. A failed write tries
    /// again on the next read.
    private func welcomeOnce() {
        guard !defaults.bool(forKey: Self.welcomedKey) else { return }
        do {
            if let url = try NotesWelcome.write(in: folder) { noteslog.notice("notes: wrote \(url.lastPathComponent, privacy: .public)") }
            defaults.set(true, forKey: Self.welcomedKey)
        } catch { noteslog.error("notes welcome: \(String(describing: error), privacy: .public)") }
    }

    private static let welcomedKey = "notes.welcomed"

    /// Points the notes at `new`, first moving every note there when `move` (task N1); the panel and the Notes page
    /// then read the new folder.
    func changeFolder(to new: URL, move: Bool) throws {
        model?.flush()
        let moved = move ? try NotesFolder.move(from: folder, to: new) : NotesFolder.Moved()
        Engine.shared?.settings.notesFolder = NotesFolder.setting(new)
        noteslog.notice("notes: folder is now \(new.path, privacy: .public), \(moved.count) moved, \(moved.renamed.count) renamed")
    }

    /// The model the panel and the Notes page share, so an edit in one shows in the other at once; a folder changed on
    /// the Notes page starts a new one.
    func currentModel() -> NotesModel {
        if let model, model.store.folder == folder { return model }
        model?.flush()
        welcomeOnce()
        let model = NotesModel(store: NoteStore(folder: folder))
        model.panelIsKey = { [weak self] in self?.isKey == true }
        model.toggleOnScreen = { [weak self] in self?.togglePinned() }
        self.model = model
        dropPanel()
        return model
    }

    private func makePanel(_ model: NotesModel) -> KeyPanel {
        tiling = windowed
        docked = tiled && !tiling
        // A tile takes the width the tiler gives it, which may be under a floating note's least.
        let least = tiling ? Self.tileMinSize : Self.minSize
        let panel = HUD.makePanel(NotesPanelView(model: model).frame(minWidth: least.width, minHeight: least.height)
                                    .modifier(NotesSolid()), surface: .notes,
                                  // Tiled or a tile, its face fills its room: no shadow's room past it, over the window beside it.
                                  shadow: floating,
                                  // A tile activates Pilot as a window does, so a press on it moves the tiler's focus to it.
                                  activates: tiling)
        if !docked { holdColumn(nil) }
        // Docked or a tile, the tiler alone places and sizes it: a hand move or resize would fight it.
        if floating { Self.armResize(panel) }
        panel.isMovableByWindowBackground = floating
        panel.isMovable = floating
        panel.level = level
        panel.collectionBehavior = tiling ? [] : [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.title = "Quick notes"
        // Laid out by Pilot's tiler as a window (OwnApp).
        if tiling { panel.identifier = TilerOwnWindows.tileIdentifier }
        // A restyled panel's window holds its shadow's margins round the face (PopSurface): the size and place kept are
        // the face's, whichever style saved them, so a switch of style never shrinks or moves the note.
        let margins = panel.margins
        let saved = panel.setFrameUsingName(Self.frameName) ? panel.frame : nil
        let screen = Screens.focusedScreen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? .zero
        panel.setFrame(Self.frame(saved: saved, savedMargins: Self.savedMargins(defaults), margins: margins, screen: screen), display: false)
        panel.minSize = PopSurface.window(least, margins)
        // The tiler gives a tile its frame; it starts at the floating one, which it never saves over.
        if tiling { return panel }
        guard docked else {
            Self.saveMargins(margins, defaults)
            panel.setFrameAutosaveName(Self.frameName)
            return panel
        }
        dock(panel)
        return panel
    }

    /// The docked panel's face fills the column at its screen's right edge, which the tiler then keeps free.
    private func dock(_ panel: KeyPanel) {
        guard let screen = Screens.focusedScreen ?? NSScreen.main else { return }
        let block = Engine.shared?.pilotBlock.block
        let (outer, inner) = block.map { $0.gapsOn ? ($0.gaps.outer, $0.gaps.inner) : (0, 0) } ?? (0, 0)
        // The tiler's room (the top bar's and the dock's taken off), its right edge the screen's less the outer gap, so a
        // column a note held a moment ago never narrows the next.
        let usable = TilerArea.usable(on: screen) ?? screen.visibleFrame
        let face = Self.tiledFace(CGRect(x: usable.minX, y: usable.minY, width: screen.visibleFrame.maxX - CGFloat(outer) - usable.minX, height: usable.height))
        panel.setFrame(PopSurface.window(face: face, panel.margins), display: false)
        holdColumn(PilotBlock.BarInset(monitor: screen.localizedName, height: Int(face.width.rounded(.up)) + inner))
        home = .on(screen)
    }

    /// The share of the room a tiled note takes, never under its smallest width nor over half the room.
    static let tiledShare: CGFloat = 0.25

    /// The tiled note's face in `area` (the room the tiler lays windows in, AppKit's coordinates): its right column, a
    /// quarter of the width, the full height. A column rather than a corner: the tiler keeps a screen edge free whatever
    /// the layout (tiles, the scrolling strip), never a corner, and a note reads down a tall column.
    static func tiledFace(_ area: CGRect) -> CGRect {
        let width = min(max((area.width * tiledShare).rounded(), minSize.width), (area.width / 2).rounded(.down))
        return CGRect(x: area.maxX - width, y: area.minY, width: width, height: area.height)
    }

    /// Holds `new` free in the tiler (nil frees it), writing the block only when it changed.
    private func holdColumn(_ new: PilotBlock.BarInset?) {
        guard new != column, let store = Engine.shared?.pilotBlock else { return }
        column = new
        Task {
            do { try await store.writeNotesColumn(new.map { [$0] } ?? []) } catch {
                noteslog.error("notes column: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Resizable from its face's edges and corners, a comfortable band either side of each, whatever the Look: on Glass
    /// its face has no margins, and a borderless window then had only AppKit's hairline edge, which the editor's I-beam
    /// took straight back (Sven, 2026-12-10).
    static func armResize(_ panel: KeyPanel) {
        panel.resizesFromFace(withoutMargins: true, band: grabBand)
    }

    static let grabBand: CGFloat = 8

    private static let frameName = "PilotQuickNotes"
    /// The margins round the face of the panel that saved the frame under frameName last; none before styles.
    private static let marginsKey = "notes.frameMargins"
    private let defaults = UserDefaults.pilot()

    /// The panel's frame: the face of a `saved` frame (saved by a panel with `savedMargins` round its face), else the
    /// default size centred on `screen`, at least the smallest size, its top edge kept, with `margins` round it.
    static func frame(saved: CGRect?, savedMargins: NSEdgeInsets, margins: NSEdgeInsets, screen: CGRect) -> CGRect {
        let face = saved.map { PopSurface.face($0, savedMargins) } ?? CGRect(x: screen.midX - defaultSize.width / 2, y: screen.midY - defaultSize.height / 2, width: defaultSize.width, height: defaultSize.height)
        let size = CGSize(width: max(face.width, minSize.width), height: max(face.height, minSize.height))
        let window = PopSurface.window(size, margins)
        return CGRect(x: face.minX - margins.left, y: face.maxY + margins.top - window.height, width: window.width, height: window.height)
    }

    static func savedMargins(_ defaults: UserDefaults) -> NSEdgeInsets {
        guard let m = defaults.array(forKey: marginsKey) as? [Double], m.count == 4 else { return NSEdgeInsetsZero }
        return NSEdgeInsets(top: m[0], left: m[1], bottom: m[2], right: m[3])
    }

    static func saveMargins(_ m: NSEdgeInsets, _ defaults: UserDefaults) {
        defaults.set([m.top, m.left, m.bottom, m.right].map(Double.init), forKey: marginsKey)
    }

    /// The panel's own keys (NotesKey); anything else goes on to the editor or the list's field.
    private func handle(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags, _ key: String?) -> Bool {
        guard let model, let command = NotesKey.pressed(code, modifiers, key, model: model, responder: panel?.firstResponder) else { return false }
        if command == .hide { hide() } else { model.perform(command) }
        return true
    }

    /// A click outside the panel hides it (Q114 item 5, Sven 2026-10-15), unless a sheet is over it (clickHides), and still lands where it was made: the monitors
    /// only watch, never take or post an event. A press that moves away before it lets go is a drag (a picture dragged
    /// in from Finder), so the panel stays for the drop.
    private func watchClicks() {
        clickMonitors.forEach(NSEvent.removeMonitor)
        let kinds: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp]
        // Another app's windows, the desktop and the menu bar: every event a global monitor sees is outside Pilot.
        let global = NSEvent.addGlobalMonitorForEvents(matching: kinds) { [weak self] event in
            let (type, at) = (event.type, NSEvent.mouseLocation)
            MainActor.assumeIsolated { self?.click(type, at: at, outside: true) }
        }
        // Pilot's own other windows (the app window, the bar): outside too; the panel and its child windows are not, nor
        // the selection pill and its Ask AI bubble, which work on the note's selected text.
        let local = NSEvent.addLocalMonitorForEvents(matching: kinds) { [weak self] event in
            let (type, at, window) = (event.type, NSEvent.mouseLocation, event.window)
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel else { return }
                self.click(type, at: at, outside: window.map { !Self.keeps($0, panel: panel) } ?? false)
            }
            return event
        }
        clickMonitors = [global, local].compactMap { $0 }
    }

    private func click(_ type: NSEvent.EventType, at point: CGPoint, outside: Bool) {
        switch type {
        case .leftMouseDown, .rightMouseDown:
            outsideDown = outside ? point : nil
            if outside { noteslog.debug("notes panel: press outside at \(Int(point.x)),\(Int(point.y))") }
        default:
            defer { outsideDown = nil }
            guard outside, Self.isClick(from: outsideDown, to: point) else {
                if outside { noteslog.debug("notes panel: release outside, no click (pressed outside: \(self.outsideDown != nil))") }
                return
            }
            guard Self.clickHides(panel, stays: stays) else { return noteslog.debug("notes panel: a click outside, pinned, tiled or a sheet up so it stays") }
            noteslog.notice("notes panel: a click outside hides it")
            // After the event is handed on, so the click lands first.
            DispatchQueue.main.async { if self.isShown { self.hide() } }
        }
    }

    /// Another app taking the keyboard hides the panel too, as it does the menu and the clipboard (Sven, build 2363:
    /// "if i click something else outside of notes it doesnt close"): the click monitors alone missed any way out that is
    /// not a clean click they both see, such as Cmd+Tab, a Hyper switch or a press they never get the release of. Pilot's
    /// own windows (the menu, the clipboard, the pill) are left to the click monitors, so Hyper+Space or Hyper+V over a
    /// note keeps it; pinning keeps it too. A press still held (a picture dragged in from Finder) waits for its release:
    /// dropped on the panel, it stays.
    private func watchKeyboard(_ panel: NSPanel) {
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.resigned() }
        }
    }

    private func resigned(afterPress: Bool = false) {
        guard isShown, !stays, let panel else { return }
        guard NSEvent.pressedMouseButtons == 0 else {
            guard afterPress || !awaitingRelease else { return }
            if !afterPress { noteslog.debug("notes panel: lost the keyboard with a press held; waits for its release") }
            awaitingRelease = true
            // A look every 0.1 s while the press is held: the click monitors may never see its release.
            return DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.resigned(afterPress: true) }
        }
        awaitingRelease = false
        // On the run loop's next turn, once the window that took the keyboard is key.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isShown, Self.clickHides(panel, stays: self.stays), !panel.isKeyWindow else { return }
            // Pilot's own window (the menu or the clipboard opened over the note, the pill): the click monitors decide.
            if let key = NSApp.keyWindow {
                return noteslog.debug("notes panel: Pilot's \(String(describing: type(of: key)), privacy: .public) took the keyboard; stays")
            }
            if afterPress, panel.frame.contains(NSEvent.mouseLocation) {
                return noteslog.debug("notes panel: a press from outside let go over it (a drop); stays")
            }
            noteslog.notice("notes panel: another app took the keyboard, it hides")
            self.hide()
        }
    }

    /// A click in `key` is in the panel: the panel, a child of it, the selection pill and its Ask AI bubble, which work
    /// on the note's selected text, or the image viewer a note's picture opened (NotesPictureClick), so a zoom there
    /// keeps the note.
    static func keeps(_ key: NSWindow, panel: NSWindow) -> Bool {
        // The tip too: its Undo after Move to Trash brings the note back into the panel it was trashed from.
        key === panel || key.parent === panel || key.identifier == SelectionTools.panelID || key is ImageViewerPanel || HUD.isTip(key)
    }

    /// A click outside hides the panel unless it is pinned or tiled, or a sheet is over it: Picture…'s file picker
    /// (NotesFormatBar) runs out of process, so a click in it reads as outside, and hiding the note took the picker
    /// with it (Sven, build 3659).
    static func clickHides(_ panel: NSWindow?, stays: Bool) -> Bool {
        !stays && panel?.attachedSheet == nil
    }

    /// A press and its release within 4 points of each other: a click, not a drag.
    static func isClick(from down: CGPoint?, to up: CGPoint) -> Bool {
        guard let down else { return false }
        return hypot(up.x - down.x, up.y - down.y) <= 4
    }
}

/// What a key does in the notes panel, by the state it is in (Q115, Q116, Sven 2026-10-15). Escape steps back one place:
/// the Trash question keeps the note, the note hands the keyboard to the list, the list hides the panel. Return answers
/// the question or opens the highlighted note; ↑↓ move through the list; Cmd+P pins the panel on screen and Cmd+Shift+P
/// the note (Q317, Sven 2026-11-21), Cmd+N makes a note, Cmd+Backspace asks before the Trash from the list, or deletes
/// a note with no words in it, and is the editor's delete to the line's start otherwise (P56, Sven build 68); Cmd+K
/// opens the actions, which then hold every key: what is typed searches them, ↑↓ choose, Return runs, Cmd+P and
/// Cmd+Shift+P pin as their rows say, Escape or Cmd+K close. Nil: the key goes on to the editor or the list's field.
/// `key` is the key's characters, modifiers aside (NSEvent's charactersIgnoringModifiers).
enum NotesKey: Equatable {
    case hide, list, open, step(Int), new, pin, pinOnScreen, trash, undoTrash, closeTrash, actions, closeActions, stepActions(Int), runAction
    /// Escape while the format bar's Aa styles or link field are open: they close, before anything else Escape does.
    case closePopover
    /// A character for Cmd+K's search, or nil: Backspace takes one off.
    case filterActions(String?)
    case held

    init?(code: UInt16, flags modifiers: NSEvent.ModifierFlags, key raw: String?, list: Bool, inTrash: Bool = false, actions: Bool = false,
          popover: Bool = false, empty: Bool = false) {
        let flags = modifiers.intersection([.command, .shift, .option, .control])
        let key = raw?.lowercased()
        if popover, code == 53 { self = .closePopover; return }
        if actions {
            switch (code, flags, key) {
            case (53, _, _), (_, [.command], "k"): self = .closeActions
            // Its rows show ⌘P and ⌘⇧P, so they work there too.
            case (_, [.command], "p"): self = .pinOnScreen
            case (_, [.command, .shift], "p"): self = .pin
            case (36, [], _), (76, [], _): self = .runAction
            case (126, [], _): self = .stepActions(-1)
            case (125, [], _): self = .stepActions(1)
            case (51, [], _): self = .filterActions(nil)
            default:
                // A printed character, shifted or not; anything with Command, Control or Option is held.
                if flags.subtracting(.shift).isEmpty, let raw, raw.count == 1, raw.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) {
                    self = .filterActions(raw)
                } else { self = .held }
            }
            return
        }
        // The list's own keys rest while the Trash is in its place.
        let browsing = list && !inTrash
        switch (code, flags) {
        case (53, _): self = inTrash ? .closeTrash : list ? .hide : .list
        case (36, []) where browsing, (76, []) where browsing: self = .open
        case (126, []) where browsing: self = .step(-1)
        case (125, []) where browsing: self = .step(1)
        case (51, [.command]) where browsing || empty: self = .trash
        default:
            switch (key, flags) {
            case ("n", [.command]): self = .new
            case ("p", [.command]): self = .pinOnScreen
            case ("p", [.command, .shift]): self = .pin
            case ("k", [.command]): self = .actions
            // The last Move to Trash undone, from the list: the editor's own Cmd+Z undoes typing.
            case ("z", [.command]) where list: self = .undoTrash
            default: return nil
            }
        }
    }
}

extension NotesKey {
    /// The key a press is, in the state `model` is in with `responder` holding the keyboard: the panel's and the Notes
    /// page's monitors ask this one way. The note's editor holding the keyboard means the list has let go, whatever the
    /// model last heard (focus that never reached the list's field, a click back in an editor that never lost it): the
    /// list leaves first, so Return, ↑↓ and ⌘⌫ are the editor's and never answer for the list.
    @MainActor static func pressed(_ code: UInt16, _ flags: NSEvent.ModifierFlags, _ key: String?, model: NotesModel,
                                   responder: NSResponder?) -> NotesKey? {
        if responder is NotesTextView, model.listFocused { model.leaveList() }
        return NotesKey(code: code, flags: flags, key: key, list: model.listFocused, inTrash: model.showingTrash,
                        actions: model.actions != nil, popover: model.styling || model.linking, empty: code == 51 && model.isEmptyNote)
    }
}

/// One of Cmd+K's actions on a note (Sven 2026-10-15), in the menu's groups: the note itself, its words, the formats with
/// their keys (direction B, 2026-10-18), a new one, the Trash last in the problem colour.
enum NoteAction: Equatable {
    case pin, unpin, rename, duplicate, copy, reveal, format(MarkdownFormat), editLink, new, trash
    /// Pin on screen (the panel's own pin, Q317), true while it is pinned.
    case screen(Bool)

    var title: String {
        switch self {
        case .pin: "Pin"
        case .unpin: "Unpin"
        case .screen(let on): on ? "Unpin from screen" : "Pin on screen"
        case .rename: "Rename"
        case .duplicate: "Duplicate"
        case .copy: "Copy as Markdown"
        case .reveal: "Reveal in Finder"
        case .new: "New note"
        case .trash: "Move to Trash"
        case .format(let format): format.title
        case .editLink: "Edit link…"
        }
    }

    /// The key that does it without Cmd+K, as its row shows it.
    var key: String? {
        switch self {
        case .pin, .unpin: "⌘⇧P"
        case .screen: "⌘P"
        case .new: "⌘N"
        case .trash: "⌘⌫"
        case .format(let format): format.key
        default: nil
        }
    }

    var symbol: String {
        switch self {
        case .pin: "pin"
        case .unpin: "pin.slash"
        case .screen(let on): on ? "pin.circle.fill" : "pin.circle"
        case .rename: "pencil"
        case .duplicate: "plus.square.on.square"
        case .copy: "doc.on.doc"
        case .reveal: "folder"
        case .new: "square.and.pencil"
        case .trash: "trash"
        case .format(let format): format.symbol
        case .editLink: MarkdownFormat.link.symbol
        }
    }

    var group: Int {
        switch self {
        case .pin, .unpin, .screen, .rename, .duplicate: 0
        case .copy, .reveal: 1
        case .format, .editLink: 2
        case .new: 3
        case .trash: 4
        }
    }

    var danger: Bool { self == .trash }

    /// A note's actions, the formats only for the note being `writing` in, Pin on screen only in the panel (`onScreen`
    /// its state): Scratch, never pinned, empty and kept, has only its words, Finder, the formats and New note.
    static func choices(for note: Note, writing: Bool = true, onScreen: Bool? = nil) -> [NoteAction] {
        // The link's address never shows in the note (Q285): Edit link opens the format bar's field on it.
        let formats = writing ? MarkdownFormat.keyed.map(NoteAction.format) + [.editLink] : []
        let screen = onScreen.map { [NoteAction.screen($0)] } ?? []
        if note.isScratch { return screen + [.copy, .reveal] + formats + [.new] }
        return [note.pinned ? .unpin : .pin] + screen + [.rename, .duplicate, .copy, .reveal] + formats + [.new, .trash]
    }

    /// A duplicate's words: the same, its title line ending " copy", so the two tell apart in the list.
    static func copied(_ text: String) -> String {
        let title = MarkdownFormat.titleRange(text)
        guard title.length > 0 else { return text }
        return (text as NSString).replacingCharacters(in: NSRange(location: NSMaxRange(title), length: 0), with: " copy")
    }
}

/// Cmd+K's list while open: the note it acts on, what is typed in its search and the highlighted action of the ones it
/// matches.
struct NoteActions: Equatable {
    let note: String
    let title: String
    let choices: [NoteAction]
    var index = 0
    var query = ""

    /// The actions whose title matches what is typed, as the menu's Cmd+K matches, in their groups' order.
    var visible: [NoteAction] {
        query.isEmpty ? choices : choices.filter { FuzzyRanker.score(query, in: $0.title) != nil }
    }
}
