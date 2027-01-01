import PilotCore
import SwiftUI

/// The notes panel, direction B, "note first" (P60, Sven Q307, 2026-10-18; design-refs/notes-directions-2026-10-18.html
/// section 03): the panel is the note. A 34 pt head (the list's key, where the note is listed, its words and time, ⌘K
/// and +) over the note at a 560 pt measure, no foot. Escape slides the list over the note's left edge as a drawer, its
/// search focused (180 ms, no slide under Reduce Motion); a format bar rises over a selection; the head's + opens Insert
/// (Checklist, Picture…; UI redesign T26); ⌘K holds the rest. The
/// shared shape, drawn in the picked style by its pieces (InstrumentNotes); the Notes page docks the same list
/// beside the same head and note (NotesPage).
struct NotesPanelView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var model: NotesModel
    /// The Insert menu under the head's +: open, and the row under the pointer. A render opens it from the start.
    @State private var inserting: Bool
    @State private var insertHovered: NotesInsert?

    static let drawerWidth: CGFloat = 300

    init(model: NotesModel, inserting: Bool = false, insertHovered: NotesInsert? = nil) {
        self.model = model
        _inserting = State(initialValue: inserting)
        _insertHovered = State(initialValue: insertHovered)
    }

    var body: some View {
        let drawer = model.listFocused
        VStack(spacing: 0) {
            NotesHead(model: model, listKey: true, inserting: $inserting, drags: !model.tiledOnScreen && !model.windowOnScreen)
            NotesNote(model: model, measure: NotesMeasure.panel, beside: drawer ? Self.drawerWidth : 0)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .leading) {
                    ZStack(alignment: .leading) {
                        if drawer {
                            NotesList(model: model)
                                .frame(width: Self.drawerWidth)
                                .transition(reduceMotion ? .identity : .move(edge: .leading))
                        }
                    }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: drawer)
                }
                .clipped()
        }
        // Cmd+K's actions over the note's corner, as the menu's float over its list's.
        .overlay(alignment: .bottomTrailing) { NotesActionsView(model: model).padding(12) }
        // Insert hangs under the +, over the note; a click anywhere else closes it.
        .overlay(alignment: .topTrailing) {
            if inserting {
                ZStack(alignment: .topTrailing) {
                    Color.clear.contentShape(.rect).onTapGesture { inserting = false }.accessibilityHidden(true)
                    NotesInsertMenu(hovered: $insertHovered) { item in
                        inserting = false
                        item.perform(model.editor)
                    }
                    .padding(.top, 38).padding(.trailing, 8)
                }
            }
        }
        .onChange(of: model.listFocused) { if model.listFocused { inserting = false } }
        .onChange(of: model.actions == nil) { if model.actions != nil { inserting = false } }
        .onChange(of: inserting) { if !inserting { insertHovered = nil } }
    }
}

/// The note's measure (direction B): the widest its words run, centred, the margins growing past it.
enum NotesMeasure {
    static let panel: CGFloat = 560
    static let page: CGFloat = 620

    /// The room either side of words at most `measure` wide in `width`, never under `least`.
    static func side(width: CGFloat, measure: CGFloat, least: CGFloat) -> CGFloat {
        max(least, ((width - measure) / 2).rounded(.down))
    }
}

/// The head over the note (34 pt): the list's key (the panel's; the page docks it), the note's section and title, its
/// words and when it was edited ("preview" while the list shows another), ⌘K and +: Insert's menu where the view gives
/// it one (the panel), a new note otherwise (the Notes page). Its own view, so a keystroke redraws only it and the note.
struct NotesHead: View {
    @Environment(\.style) private var style
    let model: NotesModel
    var listKey = false
    /// The Insert menu's open state, drawn by the view over the note.
    var inserting: Binding<Bool>?
    /// Its empty room drags the window (a floating panel's), as a title bar would: AppKit's background drag through the
    /// hosting view alone left the note unmovable (Sven, build 3737).
    var drags = false

    var body: some View {
        let preview = model.previewNote
        let shown = preview ?? model.note
        HStack(spacing: 8) {
            if listKey {
                NotesHeadButton(symbol: "list.bullet", label: model.listFocused ? "Hide your notes" : "Your notes") {
                    model.listFocused ? model.leaveList() : model.focusList()
                }
            }
            if let shown { crumb(shown, title: preview == nil && !shown.isScratch ? Notes.title(of: model.text) : shown.title) }
            Spacer(minLength: 8)
            if let status = status(shown, preview: preview != nil) {
                Text(status).font(mono).monospacedDigit().foregroundStyle(style.color(\.text3)).lineLimit(1).fixedSize()
            }
            // The panel's own pin (Sven, build 2363): on screen over other windows, ⌘P (Q317); a note's pin to the list's
            // top is ⌘⇧P.
            if listKey {
                NotesHeadButton(symbol: model.pinnedOnScreen ? "pin.circle.fill" : "pin.circle",
                                label: NoteAction.screen(model.pinnedOnScreen).title, shortcut: NoteAction.screen(false).key) { NotesPanel.shared.togglePinned() }
                // Tiled as the screen's right quarter beside the windows, or floating (Sven, 2026-12-10).
                NotesHeadButton(symbol: "sidebar.right", label: model.tiledOnScreen ? "Float the note" : "Tile beside your windows") {
                    NotesPanel.shared.toggleTiled()
                }
                .instrumentRaised(model.tiledOnScreen, radius: 6)
                .accessibilityAddTraits(model.tiledOnScreen ? .isSelected : [])
                // A tile among the windows, on its workspace (Sven, build 3737).
                NotesHeadButton(symbol: "rectangle.split.2x1", label: model.windowOnScreen ? "Float the note" : "Tile with your windows") {
                    NotesPanel.shared.toggleWindow()
                }
                .instrumentRaised(model.windowOnScreen, radius: 6)
                .accessibilityAddTraits(model.windowOnScreen ? .isSelected : [])
            }
            NotesHeadButton(key: "⌘K", label: "Actions") { model.perform(.actions) }
            if let inserting {
                NotesHeadButton(symbol: "plus", label: "Insert") { inserting.wrappedValue.toggle() }
                    .instrumentRaised(inserting.wrappedValue, radius: 6)
                    .accessibilityAddTraits(inserting.wrappedValue ? .isSelected : [])
            } else {
                NotesHeadButton(symbol: "plus", label: "New note") { model.new() }
            }
        }
        .padding(.horizontal, 8).frame(height: 34)
        .background { if drags { WindowDragArea() } }
        .overlay(alignment: .bottom) { EdgeRule() }
    }

    /// "Today › Ship the notes panel"; Scratch's section is its own, so it is named once.
    private func crumb(_ note: Note, title: String) -> some View {
        return HStack(spacing: 5) {
            if !note.isScratch {
                Text(Notes.section(of: note, now: .now).title).foregroundStyle(style.color(\.text3))
                Image(systemName: "chevron.right").font(.system(size: 8, weight: .semibold)).foregroundStyle(style.color(\.text3))
            }
            Text(title).foregroundStyle(style.color(\.text2)).truncationMode(.tail)
        }
        .font(crumbFont).lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    /// "49 words · 14:20" for the open note, "preview" for another, nothing for Scratch.
    private func status(_ note: Note?, preview: Bool) -> String? {
        if preview { return "preview" }
        guard let note, !note.isScratch else { return nil }
        return [NotesText.count(NotesText.words(model.text)), NotesText.stamp(note.edited, clock: false)].joined(separator: " · ")
    }

    private var crumbFont: Font { style.font(\.caption) }
    private var mono: Font { style.font(\.mono) }
}

/// The note under the head: the editor at the measure (the format bar rising over a selection), the row the list
/// previews, an emptied note's Delete and empty Scratch's invitation, each at the words' edge.
/// `beside`: the drawer's width while it covers the note's left edge, so the words sit to its right.
struct NotesNote: View {
    @Environment(\.style) private var style
    @Bindable var model: NotesModel
    let measure: CGFloat
    var beside: CGFloat = 0

    var body: some View {
        let markdown = MarkdownStyle(style: style, measure: measure)
        let preview = model.previewNote
        GeometryReader { g in
            let edge = NotesMeasure.side(width: g.size.width - beside, measure: measure, least: markdown.inset.width)
            let width = min(measure, g.size.width - beside - 2 * markdown.inset.width)
            // The open note, not the list's preview.
            let shown = preview == nil
            ZStack(alignment: .topLeading) {
                // Kept under the preview, so the caret, the scroll and Undo are where they were after.
                NotesEditor(text: $model.text, style: markdown, focused: !model.listFocused,
                            folder: model.store.folder, handle: model.editor, bar: shown && model.actions == nil, styling: $model.styling, linking: $model.linking) {
                    // A click in the note, or the window handing it the keyboard, takes it from the list.
                    if model.listFocused { model.leaveList() }
                }
                    .opacity(shown ? 1 : 0).allowsHitTesting(shown)
                if let preview {
                    MarkdownEditor(text: .constant(preview.text), style: markdown, editable: false, folder: model.store.folder)
                }
                Group {
                    if preview == nil, model.isEmptyNote {
                        NotesEmptyNote(model: model, markdown: markdown)
                    } else if preview == nil, model.note?.isScratch == true, model.text.isEmpty {
                        NotesScratchInvite(markdown: markdown).allowsHitTesting(false)
                    }
                }
                .frame(width: max(width, 0), alignment: .leading)
                .padding(.leading, edge).padding(.top, markdown.inset.height)
            }
            .padding(.leading, beside)
            .overlay(alignment: .top) {
                if let problem = model.problem { NotesProblem(text: problem).padding(.horizontal, edge + beside).padding(.top, 4) }
            }
        }
    }
}

/// The editor with its format bar (direction B): the bar rises over the selection's first line while something is
/// picked, under it when there is no room above; Aa's styles hang under the bar, or over it when there is no room under.
struct NotesEditor: View {
    @Binding var text: String
    let style: MarkdownStyle
    var editable = true
    var focused = false
    var folder: URL?
    var handle: NotesEditorHandle?
    /// The bar may show: the note is being written in, not previewed, asked about or under Cmd+K.
    var bar = true
    /// Aa's styles open (the model's, so Escape closes them and a render opens them).
    @Binding var styling: Bool
    /// The link field open (the model's): it stays where it opened while it has the keyboard and the bar goes.
    @Binding var linking: Bool
    var onFocus: (() -> Void)?
    @State private var selection: CGRect?
    /// Where the link field opened: the selection, else the caret's line.
    @State private var linkAt: CGRect?
    /// The bar's own hold on this editor.
    @State private var own = NotesEditorHandle()

    var body: some View {
        MarkdownEditor(text: $text, style: style, editable: editable, focused: focused, folder: folder, handle: handle, bar: own,
                       onFocus: { onFocus?() }, selection: $selection)
            .overlay(alignment: .topLeading) {
                if bar, editable, let selection {
                    GeometryReader { g in
                        let size = NotesFormatBar.size
                        let x = min(max(selection.minX - 8, 4), max(g.size.width - size.width - 4, 4))
                        let above = selection.minY - size.height - 6
                        let y = above >= 2 ? above : selection.maxY + 6
                        NotesFormatBar(handle: own, text: text, selection: selection, styling: $styling, linking: $linking)
                            .offset(x: x, y: y)
                        if styling {
                            let under = y + size.height + 4, height = NotesStylesMenu.height
                            NotesStylesMenu(markdown: style, current: own.held.flatMap { MarkdownFormat.style(of: $0.string, selection: $0.selectedRange()) },
                                            pick: { format in styling = false; own.apply(format) }, close: { styling = false })
                                .offset(x: min(x, max(g.size.width - NotesStylesMenu.width - 4, 4)),
                                        y: under + height <= g.size.height || y - height - 4 < 0 ? under : y - height - 4)
                        }
                    }
                }
            }
            .overlay(alignment: .topLeading) {
                if linking, editable, let at = linkAt {
                    GeometryReader { g in
                        let found = own.held.flatMap { MarkdownFormat.link(in: $0.string, selection: $0.selectedRange()) }
                        NotesLinkField(address: found?.address ?? "", existing: found != nil, apply: { address in
                            linking = false
                            own.link(address)
                        }, close: {
                            linking = false
                            if let view = own.held { view.window?.makeFirstResponder(view) }
                        })
                        .offset(x: min(max(at.minX - 8, 4), max(g.size.width - NotesLinkField.width - 4, 4)),
                                y: at.maxY + 6 + NotesLinkField.height <= g.size.height ? at.maxY + 6 : max(at.minY - NotesLinkField.height - 6, 2))
                    }
                }
            }
            // The styles go with the selection; the link field opens where the selection, else the caret, is.
            .onChange(of: selection == nil) { if selection == nil { styling = false } }
            .onChange(of: linking, initial: true) { if linking { linkAt = selection ?? own.held?.caretRect() } }
    }
}

/// The list: the drawer over the panel's note, or docked on the Notes page. Its search field (18 pt in the drawer, the
/// search type's size; 15 pt docked), then the notes: Scratch alone on top, then Pinned, Today, Yesterday and Earlier,
/// each row its title over its line of words (Q306); with words typed the matches, titles first, each showing the line
/// that matched. ↑↓ (the panel's keys) move the highlight, which the note behind previews; Return opens it.
struct NotesList: View {
    @Environment(\.style) private var style
    @Bindable var model: NotesModel
    /// On the Notes page: always shown, the field smaller, the folder's line (this folder, and one picked waiting for
    /// the move question) at the foot instead of the keys.
    var folder: (url: URL, picked: URL?)?
    @FocusState private var searchFocused: Bool

    private var docked: Bool { folder != nil }
    private var listing: Bool { model.listFocused }
    private var searching: Bool { listing && !model.query.isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            if model.showingTrash { NotesTrashView(model: model, docked: docked) } else { list }
            // The Notes page's folder line stays under the Trash as under the list.
            if let folder { NotesFolderLine(folder: folder.url, picked: folder.picked) }
        }
        .frame(maxHeight: .infinity)
        .background(style.color(docked ? \.sidebar : \.panel))
        .overlay(alignment: .trailing) { NotesRule(vertical: true, strong: !docked) }
    }

    private var list: some View {
        let matches = searching ? model.rows : []
        return VStack(spacing: 0) {
            NotesField(model: model, focused: $searchFocused, docked: docked, count: searching ? matches.count : nil)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        if searching { matchRows(matches) } else { groupedRows }
                    }
                    .padding(.horizontal, 6).padding(.top, 4).padding(.bottom, 10)
                }
                .scrollIndicators(.never)
                .fadesAtEdges()
                .onChange(of: model.selection) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
                // The drawer comes in on the open note, wherever it is in the list.
                .onAppear { if let id = model.selection { proxy.scrollTo(id) } }
            }
            if folder != nil {
                trashKey.padding(.horizontal, 6).padding(.vertical, 4).overlay(alignment: .top) { EdgeRule() }
            } else { foot }
        }
        // The field takes the keyboard with the list: once the update that turns it on is drawn, and as the drawer comes in.
        .onAppear { if model.listFocused { Task { searchFocused = true } } }
        // Only given, never taken back here: the editor takes the keyboard when the list closes (its `focused`), and a
        // field told to let go after it already had would hand the window the keyboard instead.
        .onChange(of: model.listFocused) { _, open in
            if open { Task { searchFocused = true } }
        }
        // The keyboard gone to another field (⌘F, a click elsewhere): the list lets go too, so its keys (Return, ↑↓,
        // Escape, ⌘⌫) never act behind the field that has it. The Trash taking the list's place keeps the drawer.
        .onChange(of: searchFocused) { had, has in
            if had, !has, model.listFocused, !model.showingTrash { model.leaveList() }
        }
    }

    /// The Trash's door, under the list.
    private var trashKey: some View {
        Button { model.openTrash() } label: {
            HStack(spacing: 6) {
                Image(systemName: "trash").font(.system(size: 11, weight: .medium)).frame(width: 14).accessibilityHidden(true)
                Text("Bin").styleText(\.caption)
            }
            .foregroundStyle(style.color(\.text3)).padding(.horizontal, 6).frame(minHeight: 26).contentShape(.rect)
        }
        .buttonStyle(.plain).focusable(false).help("Notes moved to the Bin. \(NoteTrash.rule)")
    }

    @ViewBuilder private var groupedRows: some View {
        ForEach(Array(model.groups.enumerated()), id: \.element.title) { index, group in
            if group.section != .scratch && group.section != .welcome {
                NotesEyebrow(text: group.title).padding(.horizontal, 10).padding(.top, index == 0 ? 8 : 16).padding(.bottom, 6)
            }
            ForEach(group.notes) { note in
                let line = Notes.line(of: note.text)
                row(note, title: Text(note.title), line: note.isScratch ? nil : Text(line.isEmpty ? " " : line), time: time(note, in: group.section))
            }
        }
    }

    /// The list filtered by what is typed in its field, best match on top; a match in a note's words shows that line.
    @ViewBuilder private func matchRows(_ rows: [Note]) -> some View {
        if rows.isEmpty {
            Text("No note matches").styleText(\.caption).foregroundStyle(style.color(\.text3)).padding(.horizontal, 10).frame(minHeight: 30)
        }
        ForEach(rows) { note in
            let line = Notes.line(of: note.text, query: model.query)
            row(note, title: NotesText.marked(note.title, model.query, style: style),
                line: Text(NotesText.underlined(line.isEmpty ? " " : line, model.query, style: style)), time: NotesText.stamp(note.edited, clock: false))
        }
    }

    /// When a row says it was edited (the mockup's): the clock under Today, the day under Earlier, none under Pinned and
    /// Yesterday nor on the welcome note; Scratch says it is empty.
    private func time(_ note: Note, in section: Notes.Section) -> String? {
        switch section {
        case .scratch: "empty"
        case .today: NotesText.stamp(note.edited, clock: true)
        case .earlier: NotesText.stamp(note.edited, clock: false)
        case .welcome, .pinned, .yesterday: nil
        }
    }

    private func row(_ note: Note, title: Text, line: Text?, time: String?) -> some View {
        let on = listing ? note.id == model.selection : note.id == model.current
        return Button { model.open(note.id) } label: {
            NotesRow(note: note, title: title, line: line, time: time, on: on, open: note.id == model.current)
        }
        .buttonStyle(.plain).focusable(false)
        .id(note.id)
        .accessibilityAddTraits(note.id == model.current ? .isSelected : [])
        .contextMenu { NotesRowMenu(model: model, note: note) }
    }

    /// The drawer's keys (the mockup's): ↵ Open, ⌘K Actions, esc Hide; the Trash's door at the end.
    private var foot: some View {
        HStack(spacing: 8) {
            NotesKeyHints(hints: NotesText.listKeys)
            Spacer(minLength: 4)
            trashKey
        }
        .padding(.leading, 12).padding(.trailing, 6).frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        .overlay(alignment: .top) { EdgeRule() }
    }
}

/// A row's context menu: Pin or Unpin, Reveal in Finder and Move to Bin; Scratch, never pinned or trashed, says so.
private struct NotesRowMenu: View {
    let model: NotesModel
    let note: Note

    var body: some View {
        if note.isScratch {
            // Said, not hidden, so a right-click on Scratch never looks broken.
            Button(NotesText.scratchStays) {}.disabled(true)
            Divider()
            Button("Reveal in Finder") { model.reveal(note.id) }
        } else {
            Button(note.pinned ? "Unpin" : "Pin") { model.pin(note.id, !note.pinned) }.keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Reveal in Finder") { model.reveal(note.id) }
            Divider()
            Button("Move to Bin", role: .destructive) { model.trash(note.id) }
                .keyboardShortcut(.delete, modifiers: .command)
        }
    }
}

// MARK: Pieces, drawn by each style (InstrumentNotes)

/// A note's row: its glyph (Scratch's scribble, a pin), its title over its line of words, when it was edited; `on` (the
/// open note, or the highlighted one while the list has the keyboard) picked.
struct NotesRow: View {
    @Environment(\.style) var style
    let note: Note
    let title: Text
    let line: Text?
    let time: String?
    let on: Bool
    let open: Bool

    var glyph: String? { note.isScratch ? "scribble" : note.pinned ? "pin" : nil }

    var body: some View {
        instrument
    }
}

/// The list's search field: a click on it gives the list the keyboard, as Escape does; it filters while the list has
/// it.
struct NotesField: View {
    @Environment(\.style) var style
    @Bindable var model: NotesModel
    var focused: FocusState<Bool>.Binding
    let docked: Bool
    /// The matches while words are typed.
    let count: Int?

    /// What the field says while empty, its own prompt in AppKit too: the one way to tell it from the window's other
    /// fields, as SwiftUI gives a field no name AppKit can read (HUD.isActionsFilter tells Cmd+K's filter the same way).
    static let prompt = "Find a note"

    /// Whether `responder` is this field's editor: the list's own field has the keyboard.
    static func holds(_ responder: NSResponder?) -> Bool {
        guard let field = (responder as? NSTextView)?.delegate as? NSTextField else { return false }
        return (field.placeholderAttributedString?.string ?? field.placeholderString) == prompt
    }

    var body: some View {
        Group {
            instrument
        }
        // Off while the note has the keyboard, so nothing hands the field focus behind the list's back.
        .disabled(!model.listFocused)
        .overlay {
            if !model.listFocused {
                Button { model.focusList() } label: { Color.clear.contentShape(.rect) }
                    .buttonStyle(.plain).focusable(false).accessibilityLabel("Find a note")
            }
        }
    }
}

/// A button in the head: a glyph, or ⌘K's cap.
struct NotesHeadButton: View {
    @Environment(\.style) var style
    var symbol: String?
    var key: String?
    let label: String
    /// A key named in the tooltip alone, the glyph still drawn.
    var shortcut: String?
    let action: () -> Void
    @State var hovered = false

    var body: some View {
        Button(action: action) {
            instrument
        }
        .buttonStyle(.plain).focusable(false)
        .onHover { hovered = $0 }
        .help((key ?? shortcut).map { "\(label)  \($0)" } ?? label).accessibilityLabel(label)
    }
}

/// Empty Scratch's invitation (direction B): a big quiet "Write anything.", what Scratch is, and its keys.
struct NotesScratchInvite: View {
    let markdown: MarkdownStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Write anything.").font(Font(markdown.h1.font)).tracking(markdown.h1.tracking).foregroundStyle(Color(markdown.muted))
                .frame(height: markdown.h1.line, alignment: .leading).padding(.bottom, 4)
            Text("What you write becomes its own note, and Scratch stays empty for the next one.")
                .font(Font(markdown.body)).lineSpacing(markdown.line - markdown.body.pointSize * 1.2).foregroundStyle(Color(markdown.muted))
                .frame(maxWidth: 460, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            NotesKeyHints(hints: NotesText.scratchKeys).padding(.top, 16)
        }
    }
}

/// Keys and what each does, the caps first (the mockup's .hint), in a row.
struct NotesKeyHints: View {
    @Environment(\.style) private var style
    let hints: [KeyHint]

    var body: some View {
        HStack(spacing: 16) {
            ForEach(Array(hints.enumerated()), id: \.offset) { _, hint in
                HStack(spacing: 6) {
                    NotesCaps(key: hint.key)
                    if !hint.label.isEmpty {
                        Text(hint.label).font(style.font(\.caption))
                            .foregroundStyle(style.color(\.text3))
                    }
                }
                .accessibilityElement(children: .ignore).accessibilityLabel("\(hint.key) \(hint.label)")
            }
        }
        .lineLimit(1).fixedSize()
    }
}

/// A key as the style's caps: "⌘⇧L" is ⌘, ⇧ and L.
struct NotesCaps: View {
    @Environment(\.style) private var style
    let key: String

    var body: some View {
        InstrumentKeys(caps: InstrumentHint.caps(key), hyper: false)
    }
}

/// A group's small capitals.
struct NotesEyebrow: View {
    @Environment(\.style) private var style
    let text: String

    var body: some View {
        InstrumentEyebrow(text: text)
    }
}

/// A hairline in Instrument; `strong` the drawer's edge over the note.
struct NotesRule: View {
    @Environment(\.style) private var style
    var vertical = false
    var strong = false

    var body: some View {
        InstrumentRule(vertical: vertical, role: strong ? \.line2 : \.line)
    }
}

/// A failed read or write, over the note.
private struct NotesProblem: View {
    @Environment(\.style) private var style
    let text: String

    var body: some View {
        InstrumentAttention(text: text)
    }
}

/// The words the panel prints about a note.
@MainActor
enum NotesText {
    private static let clock = formatter("HH:mm")
    private static let day = formatter("d MMM")

    private static func formatter(_ format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.dateFormat = format
        return formatter
    }

    /// "14:20" with `clock` (a day's group) and for today; "7 Oct" otherwise.
    static func stamp(_ date: Date, clock: Bool) -> String {
        clock || Calendar.current.isDateInToday(date) ? self.clock.string(from: date) : day.string(from: date)
    }

    /// "today at 14:20", "yesterday at 21:40", "on 6 Oct at 16:22".
    static func when(_ date: Date) -> String {
        let calendar = Calendar.current
        let day = calendar.isDateInToday(date) ? "today" : calendar.isDateInYesterday(date) ? "yesterday" : "on \(self.day.string(from: date))"
        return "\(day) at \(clock.string(from: date))"
    }

    /// Empty Scratch's keys, the drawer's, and the Trash's (direction B: no foot, each where it applies).
    static let scratchKeys: [KeyHint] = [("esc", "your notes"), ("⌘K", "actions"), ("⌘N", "new note")]
    static let listKeys: [KeyHint] = [("↵", "Open"), ("⌘K", "Actions"), ("esc", "Hide")]
    static let trashKeys: [KeyHint] = [("esc", "Back")]

    /// A trashed note's line: "moved here today at 14:20 · 30 days left".
    static func trashed(_ note: TrashedNote, now: Date) -> String {
        let days = max(Int(ceil(note.expires.timeIntervalSince(now) / 86_400)), 0)
        return "moved here \(when(note.trashed)) · \(ExtensionsPageView.plural(days, "day")) left"
    }

    static let scratchStays = "Scratch always stays on top. You can't move it to the Bin"
    /// ⌘P on Scratch: it is never pinned; what is written in it becomes a note ⌘P pins.
    static let scratchUnpinned = "Scratch already stays on top. Write something in it, then press ⌘⇧P to pin that as a note"

    /// "1 word", "49 words".
    static func count(_ words: Int) -> String { "\(words) \(words == 1 ? "word" : "words")" }

    /// The words in a note: runs with a letter or digit in them, a task's `[x]` not counted.
    static func words(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count { word in
            word.contains { $0.isLetter || $0.isNumber } && word.lowercased() != "[x]"
        }
    }

    /// The title with the typed letters in the text colour on an underline, as the menu marks what was typed.
    static func marked(_ title: String, _ query: String, style: StyleTokens) -> Text {
        var text = AttributedString(title)
        let lit = lit(query, in: title)
        var at = text.startIndex
        for n in 0..<title.count {
            let next = text.characters.index(after: at)
            if lit.contains(n) { mark(&text[at..<next], style: style) }
            at = next
        }
        return Text(text)
    }

    /// A row's line with each typed word underlined where it shows.
    static func underlined(_ line: String, _ query: String, style: StyleTokens) -> AttributedString {
        var text = AttributedString(line)
        for word in query.split(whereSeparator: \.isWhitespace) {
            var from = text.startIndex
            while let found = text[from...].range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) {
                mark(&text[found], style: style)
                from = found.upperBound
            }
        }
        return text
    }

    private static func mark(_ run: inout AttributedSubstring, style: StyleTokens) {
        run.foregroundColor = style.color(\.text)
        run.underlineStyle = Text.LineStyle(pattern: .solid, color: style.color(\.text3))
    }

    /// Which of `title`'s characters each typed word lights: a run of it (at a word's start first), else its letters at
    /// word starts ("sc" in Shippers Club), else its letters in order.
    static func lit(_ query: String, in title: String) -> Set<Int> {
        func fold(_ c: Character) -> Character { String(c).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).first ?? c }
        let chars = Array(title), letters = chars.map(fold)
        let starts = chars.indices.map { j in
            j == 0 || !(chars[j - 1].isLetter || chars[j - 1].isNumber) || (chars[j].isUppercase && chars[j - 1].isLowercase)
        }
        var lit = Set<Int>()
        for word in query.split(whereSeparator: \.isWhitespace).map({ $0.map(fold) }) {
            func run() -> [Int]? {
                guard word.count <= letters.count else { return nil }
                let found = (0...(letters.count - word.count)).filter { Array(letters[$0..<($0 + word.count)]) == word }
                return (found.first { starts[$0] } ?? found.first).map { Array($0..<($0 + word.count)) }
            }
            func inOrder(startsOnly: Bool) -> [Int]? {
                var picked: [Int] = [], j = 0
                for c in word {
                    while j < letters.count, letters[j] != c || (startsOnly && !starts[j]) { j += 1 }
                    guard j < letters.count else { return nil }
                    picked.append(j); j += 1
                }
                return picked
            }
            lit.formUnion(run() ?? inOrder(startsOnly: true) ?? inOrder(startsOnly: false) ?? [])
        }
        return lit
    }
}
