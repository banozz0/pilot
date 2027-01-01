import AppKit
import OSLog
import PilotCore
import SwiftUI

let canvasLog = Logger(subsystem: "dev.banozz.pilot", category: "canvas")

/// One canvas's window in the canvas process (spec canvas T3, Decisions: Window): its name in the title bar, typed over
/// to rename it; the tool pill on top; the canvas; the footer at the bottom right (the save state, the zoom, Undo and
/// Redo, Actions ⌘K). SuperCmd's size (800 to 1200 by 600 to 900, 200 pt short of the screen, at least 640 × 480),
/// centred on the display the launcher was on, a normal window, never on top; macOS full screen on the green button or
/// ⌃⌘F (coordinator pick for Q1, overnight 2026-12-19). Saved 1.5 s after the last change, off the main thread, and
/// before it closes: Esc with nothing picked, ⌘W, the close button.
@MainActor
final class CanvasWindowController: NSObject, NSWindowDelegate {
    let store: CanvasStore
    private(set) var url: URL
    private(set) var file: CanvasFile
    let window: NSWindow
    let canvas: CanvasView
    let chrome = CanvasChrome()
    private var saveTimer: Timer?
    /// What the file holds as last written: a save writes only when the canvas differs.
    private var written: CanvasFile
    /// Told once the window has closed and its last save is done.
    var onClosed: (() -> Void)?
    /// Told after each save, with the file's place (a rename moves it).
    var onSaved: ((URL) -> Void)?
    static let saveDelay: TimeInterval = 1.5
    /// The window has saved and closed: the process ends next.
    private(set) var closed = false

    init(store: CanvasStore, url: URL, file: CanvasFile, screen: NSScreen?) {
        self.store = store
        self.url = url
        self.file = file
        written = file
        let room = screen?.visibleFrame.size ?? CGSize(width: 1440, height: 900)
        let size = CGSize(width: max(800, min(1200, room.width - 200)), height: max(600, min(900, room.height - 200)))
        window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: true)
        canvas = CanvasView(frame: CGRect(origin: .zero, size: size), marks: file.marks, style: file.style, viewport: file.view,
                            ground: CanvasRender.groundPicture(file.style, in: store))
        super.init()
        window.minSize = CGSize(width: 640, height: 480)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = file.title
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.fullScreenPrimary]
        window.tabbingMode = .disallowed
        window.delegate = self
        window.appearance = NSAppearance(named: file.style.dark ? .darkAqua : .aqua)
        let content = NSView(frame: CGRect(origin: .zero, size: size))
        content.addSubview(canvas)
        canvas.frame = content.bounds
        window.contentView = content
        chrome.title = file.title
        chrome.style = file.style
        chrome.zoom = canvas.viewport.zoom
        chrome.tool = canvas.tool
        addChrome(to: content)
        canvas.onChange = { [weak self] in self?.edited() }
        canvas.onEscape = { [weak self] in self?.window.performClose(nil) }
        canvas.onToolChange = { [weak self] in self?.chrome.tool = self?.canvas.tool ?? .pen }
        // Centred on the launcher's display (the main app names it at spawn), else the main one.
        let visible = (screen ?? NSScreen.main)?.visibleFrame ?? CGRect(origin: .zero, size: room)
        window.setFrameOrigin(CGPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2))
        window.makeFirstResponder(canvas)
    }

    private func addChrome(to content: NSView) {
        let look = Look.shared
        let bar = NSHostingView(rootView: AnyView(CanvasToolbar(model: canvas.model, chrome: chrome) { [weak self] in self?.act($0) }
            .styled(.hud, look: look).pilotTheme(look: look)))
        let footer = NSHostingView(rootView: AnyView(CanvasFooter(model: canvas.model, chrome: chrome) { [weak self] in self?.act($0) }
            .styled(.hud, look: look).pilotTheme(look: look)))
        let panels = NSHostingView(rootView: AnyView(CanvasPanels(chrome: chrome) { [weak self] in self?.act($0) }
            .styled(.hud, look: look).pilotTheme(look: look)))
        let title = NSHostingView(rootView: AnyView(CanvasTitle(chrome: chrome) { [weak self] in self?.rename(to: $0) ?? false }
            .styled(.hud, look: look).pilotTheme(look: look)))
        for view in [bar, footer, panels, title] {
            view.sizingOptions = .intrinsicContentSize
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            // The tool pill on top, under the title's pill (Decisions: Window): side by side they meet in an 800 pt window.
            bar.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            bar.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 8),
            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
            // ⌘K's list and Style… over the footer's corner.
            panels.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            panels.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -8),
            // Past the traffic lights, in the title bar's band.
            title.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 84),
            title.topAnchor.constraint(equalTo: content.topAnchor, constant: 5),
        ])
    }

    func show(offscreen: Bool) {
        if offscreen {
            // Laid out at its size, never ordered front: an agent's proof draws nothing on the Mac.
            window.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
            window.contentView?.layoutSubtreeIfNeeded()
            return
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    // MARK: Actions

    enum Action {
        case tool(CanvasTool), colour(Int), undo, redo, zoomIn, zoomOut, actual, fit, actions
        case copyImage, exportImage, style(CanvasStyle), keepStyle, showInFinder, trash, newCanvas, canvases
        /// Rename: the title takes the keyboard; Style…: its picker over the footer; Picture…: Custom's page from a file;
        /// Dismiss: the panel goes and the canvas takes the keyboard back.
        case rename, styles, picture, dismiss
    }

    func act(_ action: Action) {
        switch action {
        case .tool(let tool): canvas.pick(tool)
        case .colour(let index): canvas.model.setColour(index); canvas.needsDisplay = true
        case .undo: canvas.model.undo(); canvas.needsDisplay = true; edited()
        case .redo: canvas.model.redo(); canvas.needsDisplay = true; edited()
        case .zoomIn: canvas.zoomStep(true)
        case .zoomOut: canvas.zoomStep(false)
        case .actual: canvas.zoomActual()
        case .fit: canvas.fit()
        case .actions:
            chrome.panel = chrome.panel == .actions ? nil : .actions
        case .rename: chrome.renaming = true
        case .styles: chrome.panel = .style
        case .dismiss: chrome.panel = nil
        case .picture: CanvasActions.pickPicture(for: self)
        case .copyImage: copyImage()
        case .exportImage: exportImage()
        case .style(let style): setStyle(style)
        case .keepStyle: keepStyle()
        case .showInFinder: NSWorkspace.shared.activateFileViewerSelecting([url])
        case .trash:
            // Saved and closed first (the closed event said); then the main app moves the file.
            window.performClose(nil)
            if closed { CanvasRole.say(["event": "trash", "id": file.id]) }
        case .newCanvas: CanvasRole.say(["event": "new"])
        case .canvases: CanvasRole.say(["event": "canvases"])
        }
        // The keyboard back on the canvas, unless a panel or the title has it.
        if chrome.panel == nil, !chrome.renaming, window.firstResponder !== canvas, canvas.model.typing == nil { window.makeFirstResponder(canvas) }
    }

    // MARK: Saving

    /// The canvas as it is now, as its file would keep it.
    var current: CanvasFile {
        var now = file
        now.marks = canvas.model.marks
        now.view = canvas.viewport
        now.style = canvas.style
        return now
    }

    /// Called on every pan and zoom too: the chrome is set only when it changes, and the canvas read once.
    private func edited() {
        if chrome.zoom != canvas.viewport.zoom { chrome.zoom = canvas.viewport.zoom }
        let now = current
        guard now.marks != written.marks || now.style != written.style || now.view != written.view else { return }
        if chrome.state != .saving { chrome.state = .saving }
        scheduleSave()
    }

    private func scheduleSave() {
        saveTimer?.invalidate()
        saveTimer = Timer.scheduledTimer(withTimeInterval: Self.saveDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.autosave() }
        }
    }

    /// Every write, the autosave's and a closing save's, in order on one queue: a closing save waits for the one before.
    nonisolated private static let writer = DispatchQueue(label: "dev.banozz.pilot.canvas.save", qos: .userInitiated)

    /// The canvas when it differs from what its file holds, stamped as edited now; nil when there is nothing to write,
    /// or it may not be written (Read-only, from a newer Pilot).
    private func due() -> CanvasFile? {
        var now = current
        guard now != written else { return nil }
        guard file.writable else { chrome.state = .readOnly; return nil }
        now.edited = Date()
        return now
    }

    /// A write landed: Saved, the launcher's picture when the drawing changed, and the main app told.
    private func landed(_ now: CanvasFile) {
        file = now
        written = now
        chrome.state = .saved
        writePreview(now)
        onSaved?(url)
    }

    /// The 1.5 s save: written off the main thread (Decisions: Saving), the footer on Saving… until it lands. Never while
    /// a text is typed: its words are not a mark yet, so it waits for the typing's end. Queued at once, so a closing
    /// save, a rename or an end always waits for it (`save` drains the queue first).
    private func autosave() {
        saveTimer = nil
        if canvas.model.typing != nil { return scheduleSave() }
        guard let now = due() else { if file.writable { chrome.state = .saved }; return }
        let job = Unchecked((store, now, url, disk, Weak(self)))
        Self.writer.async {
            let (store, now, url, disk, owner) = job.value
            let failure: String?
            do { try store.save(now, to: url); failure = nil } catch { failure = error.localizedDescription }
            disk.record(now, failure: failure)
            DispatchQueue.main.async { MainActor.assumeIsolated { owner.value?.autosaved(now, failure: failure) } }
        }
    }

    /// An autosave landed, after everything queued before it: Saved, or Not saved with the canvas due again.
    private func autosaved(_ now: CanvasFile, failure: String?) {
        guard let failure else {
            // A save since may have written past it.
            if written.edited <= now.edited { landed(now) }
            return
        }
        canvasLog.error("canvas: not saved: \(failure, privacy: .public)")
        chrome.state = .failed
    }

    /// Writes the canvas when it differs from what the file holds, once every queued write has landed; false when
    /// the write failed (the footer says Not saved, and the window stays).
    @discardableResult
    func save() -> Bool {
        saveTimer?.invalidate()
        saveTimer = nil
        canvas.commitText()
        // What the file holds now: the queue drained, an autosave's outcome read where it was written.
        Self.writer.sync {}
        if let held = disk.held { written = held }
        guard let now = due() else {
            if !file.writable, current != written { return false }
            if chrome.state != .idle { chrome.state = .saved }
            return true
        }
        let store = store, url = url, disk = disk
        do {
            try Self.writer.sync {
                try store.save(now, to: url)
                disk.record(now, failure: nil)
            }
        } catch {
            canvasLog.error("canvas: not saved: \(error.localizedDescription, privacy: .public)")
            chrome.state = .failed
            return false
        }
        landed(now)
        return true
    }

    /// What the file holds as the writer queue last left it: written there, read on the main thread only once the
    /// queue is drained (`save`).
    private final class Disk: @unchecked Sendable {
        private(set) var held: CanvasFile?
        func record(_ file: CanvasFile, failure: String?) { if failure == nil { held = file } }
    }

    private let disk = Disk()

    private struct Weak: @unchecked Sendable {
        weak var value: CanvasWindowController?
        init(_ value: CanvasWindowController) { self.value = value }
    }

    /// The launcher's small picture, at most 480 px, on the writer queue after the save it shows; only when the marks or
    /// the style changed (a pan or a zoom leaves it as it was). A failure only logs.
    private func writePreview(_ file: CanvasFile) {
        guard previewed?.marks != file.marks || previewed?.style != file.style else { return }
        previewed = (file.marks, file.style)
        let job = Unchecked((file, canvas.ground, store))
        Self.writer.async {
            let (file, ground, store) = job.value
            guard let picture = CanvasRender.picture(file, picture: ground, scale: 1, maxSide: CanvasRender.previewSide), let png = CanvasRender.png(picture) else { return }
            try? FileManager.default.createDirectory(at: store.previews, withIntermediateDirectories: true)
            try? png.write(to: store.preview(file.id), options: .atomic)
        }
    }

    private var previewed: (marks: [Mark], style: CanvasStyle)?

    /// Before the process ends: every write and picture still on the queue lands first.
    func finish() { Self.writer.sync {} }

    /// The process is about to end without its window's close (Dock › Quit, log out, the main app gone): saved, or, when
    /// the save fails, kept as a new canvas beside it so nothing drawn is lost. False when neither wrote: the window stays.
    func saveForEnd() -> Bool {
        if save() { return true }
        // A Read-only canvas (from a newer Pilot) with nothing drawn since it opened has nothing to keep.
        if !file.writable, current == written { return true }
        let drawn = current
        guard let kept = try? store.create(title: "\(file.title) not saved", style: drawn.style, marks: drawn.marks) else {
            canvasLog.error("canvas: not saved and not kept aside; the window stays")
            return false
        }
        canvasLog.notice("canvas: not saved, kept aside as \(kept.file.id, privacy: .public)")
        return true
    }

    /// The title typed over: the file renamed, as `pilot canvas rename` does through this window.
    @discardableResult
    func rename(to title: String) -> Bool {
        guard save() else { return false }
        guard let entry = store.entry(at: url) else { return false }
        do {
            url = try store.rename(entry, to: title)
            file = try store.load(url)
            written = current
            written.edited = file.edited
            window.title = file.title
            chrome.title = file.title
            onSaved?(url)
            return true
        } catch {
            canvasLog.error("canvas: not renamed: \(error.localizedDescription, privacy: .public)")
            chrome.title = file.title
            chrome.say("Not renamed: \(error.localizedDescription)")
            return false
        }
    }

    func setStyle(_ style: CanvasStyle) {
        chrome.style = style
        canvas.setStyle(style, ground: CanvasRender.groundPicture(style, in: store))
        window.appearance = NSAppearance(named: style.dark ? .darkAqua : .aqua)
    }

    /// A picture as Custom's page: copied into the canvases' pictures/ under a free name, so the canvas keeps it.
    func usePicture(_ from: URL) {
        do {
            let kept = try CanvasPictures.keep(try Data(contentsOf: from), in: store.pictures)
            var style = canvas.style
            style.look = .custom
            style.picture = kept.name
            setStyle(style)
        } catch {
            chrome.say("The picture could not be added")
        }
    }

    /// "Use for new canvases": the style kept beside the canvases.
    func keepStyle() {
        do { try store.keep(canvas.style); chrome.say("New canvases use \(canvas.style.look.name)") } catch { chrome.say("The style could not be saved") }
    }

    // MARK: Pictures

    /// The canvas as a picture at the screen's pixels, off the main thread; with `picked`, only the picked marks, when
    /// there are any (⇧⌘C, Decisions: Copy as image).
    func picture(picked: Bool = false) async -> CGImage? {
        var file = current
        let ids = Set(canvas.model.picked)
        if picked, !ids.isEmpty { file.marks = file.marks.filter { ids.contains($0.id) } }
        let job = Unchecked((file, canvas.ground, window.backingScaleFactor))
        return await Task.detached(priority: .userInitiated) {
            let (file, ground, scale) = job.value
            return CanvasRender.picture(file, picture: ground, scale: scale)
        }.value
    }

    func copyImage() {
        Task {
            guard let image = await picture(picked: true), let png = CanvasRender.png(image) else { return chrome.say("Not copied") }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setData(png, forType: .png)
            chrome.say("Copied")
        }
    }

    /// Export image…: a Save panel at the captures folder (coordinator pick for Q7, overnight 2026-12-19: PNG only).
    func exportImage() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "\(file.title).png"
        panel.directoryURL = CanvasRole.capturesFolder
        panel.beginSheetModal(for: window) { [weak self] answer in
            guard answer == .OK, let to = panel.url else { return }
            MainActor.assumeIsolated { self?.export(to: to) }
        }
    }

    func export(to: URL) {
        Task {
            guard let image = await picture(), let png = CanvasRender.png(image) else { return chrome.say("Not exported") }
            do { try png.write(to: to, options: .atomic); chrome.say("Exported") } catch { chrome.say("Not exported") }
        }
    }

    // MARK: Closing

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // A canvas that did not save keeps its window: closing would lose it. A Read-only one's drawing is kept aside.
        if save() { return true }
        if !file.writable { return saveForEnd() }
        chrome.say("The canvas could not be saved, so the window stays open")
        return false
    }

    func windowWillClose(_ notification: Notification) {
        closed = true
        onClosed?()
    }

    func windowDidResize(_ notification: Notification) { chrome.zoom = canvas.viewport.zoom }
}

/// What the window's chrome shows, apart from the editor's own model.
@Observable @MainActor
final class CanvasChrome {
    /// Auto-save on (nothing changed since it opened), Saving… (a change waits for its write), Saved, Not saved
    /// (Decisions: Saving), Read-only (a file from a newer Pilot).
    enum State: Equatable { case idle, saving, saved, failed, readOnly }
    var title = ""
    var zoom: CGFloat = 1
    var state = State.idle
    var tool = CanvasTool.pen
    /// The canvas's style as Style… shows it.
    var style = CanvasStyle.standard
    /// ⌘K's list or Style…'s picker over the footer, one at a time.
    enum Panel { case actions, style }
    var panel: Panel?
    /// Rename (⌘R, the row's Rename): the title's field takes the keyboard with its words picked.
    var renaming = false
    /// A short answer over the toolbar (Copied, Exported), gone after 2 s.
    private(set) var hint: String?
    @ObservationIgnored private var hintClear: Task<Void, Never>?

    func say(_ text: String) {
        hint = text
        hintClear?.cancel()
        hintClear = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { self?.hint = nil }
        }
    }

    var stateLine: String {
        switch state {
        case .idle: "Auto-save on"
        case .saving: "Saving…"
        case .saved: "Saved"
        case .failed: "Not saved"
        case .readOnly: "Read-only"
        }
    }
}

/// The canvas's toolbar: its tools in their order, each with its key; the editor's swatches; undo and redo. The editor's
/// parts (DockTool's look, Swatches, ActionCap, EditorRule, the editor pill), never copies.
struct CanvasToolbar: View {
    let model: EditorModel
    let chrome: CanvasChrome
    let act: (CanvasWindowController.Action) -> Void

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                HStack(spacing: 0) {
                    ForEach(CanvasTool.allCases, id: \.self) { t in
                        Button { act(.tool(t)) } label: { CanvasToolCap(tool: t, picked: chrome.tool == t) }
                            .buttonStyle(.plain).help("\(t.name)  \(t.key)")
                            .accessibilityLabel(t.name).accessibilityAddTraits(chrome.tool == t ? .isSelected : [])
                    }
                }
                EditorRule().padding(.horizontal, 4)
                Swatches(palette: model.palette, picked: model.colourIndex(of: model.tool)) { act(.colour($0)) }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .editorPill(radius: \.pop)
            if let hint = chrome.hint { EditorHint(text: hint) }
        }
    }
}

/// One tool's cap: its symbol, its key in the corner, the picked one in the accent, as the editor's dock draws them.
struct CanvasToolCap: View {
    @Environment(\.style) private var style
    let tool: CanvasTool
    let picked: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: style.radii.control, style: .continuous)
        Image(systemName: tool.symbol).font(.system(size: 15))
            .foregroundStyle(picked ? style.color(\.accentText) : style.color(\.text2))
            .frame(width: 34, height: 30)
            .background { if picked { shape.fill(style.color(\.accentSoft)) } }
            .overlay { if picked { shape.strokeBorder(style.color(\.accentLine)) } }
            .overlay(alignment: .bottomTrailing) {
                Text(tool.key).font(.system(size: 8, weight: .medium, design: .monospaced))
                    .foregroundStyle(style.color(\.text3)).padding(.trailing, 3).padding(.bottom, 1)
            }
            .contentShape(shape)
    }
}

/// The footer (Decisions: Window): whether it is saved, − zoom +, Undo and Redo, and the actions on ⌘K.
struct CanvasFooter: View {
    @Environment(\.style) private var style
    let model: EditorModel
    let chrome: CanvasChrome
    let act: (CanvasWindowController.Action) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(chrome.stateLine).foregroundStyle(chrome.state == .failed ? Color(Paint(EditorModel.red)) : style.color(\.text3))
            EditorRule().padding(.horizontal, 2)
            Button { act(.zoomOut) } label: { Image(systemName: "minus") }.buttonStyle(.plain).help("Zoom out  ⌘−")
                .accessibilityLabel("Zoom out")
            Button { act(.fit) } label: { Text("\(Int((chrome.zoom * 100).rounded()))%").monospacedDigit().frame(minWidth: 40) }
                .buttonStyle(.plain).help("Fit every mark  ⇧1 · 100%  ⌘0").accessibilityLabel("Zoom, fit every mark")
            Button { act(.zoomIn) } label: { Image(systemName: "plus") }.buttonStyle(.plain).help("Zoom in  ⌘=")
                .accessibilityLabel("Zoom in")
            EditorRule().padding(.horizontal, 2)
            Button { act(.undo) } label: { Image(systemName: "arrow.uturn.backward") }.buttonStyle(.plain).help("Undo  ⌘Z")
                .accessibilityLabel("Undo").disabled(!model.document.canUndo)
            Button { act(.redo) } label: { Image(systemName: "arrow.uturn.forward") }.buttonStyle(.plain).help("Redo  ⇧⌘Z")
                .accessibilityLabel("Redo").disabled(!model.document.canRedo)
            EditorRule().padding(.horizontal, 2)
            Button { act(.actions) } label: { Text("Actions  ⌘K") }.buttonStyle(.plain).help("Every action on this canvas")
        }
        .font(.system(size: 12))
        .foregroundStyle(style.color(\.text2))
        .padding(.horizontal, 12).frame(height: 30)
        .editorPill(radius: \.pop)
    }
}

/// The canvas's name in the title bar: typed over and Return renames its file.
struct CanvasTitle: View {
    @Environment(\.style) private var style
    let chrome: CanvasChrome
    /// False when the name was refused: the field goes back to the canvas's name.
    let rename: (String) -> Bool
    @State private var typed = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Untitled", text: $typed)
            .textFieldStyle(.plain)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(style.color(\.text))
            .frame(width: 240)
            // On the editor's pill, as the tools are: legible on a white page and a dark one.
            .padding(.horizontal, 10).frame(height: 26)
            .editorPill(radius: \.pop)
            .focused($focused)
            .onAppear { typed = chrome.title }
            .onChange(of: chrome.renaming) { _, now in if now { focused = true; chrome.renaming = false } }
            .onChange(of: chrome.title) { _, now in typed = now }
            .onSubmit(commit)
            .onChange(of: focused) { _, now in if !now { commit() } }
            .help("The canvas's name: type to rename it")
    }

    private func commit() {
        guard typed != chrome.title else { return }
        if typed.trimmingCharacters(in: .whitespaces).isEmpty || !rename(typed) { typed = chrome.title }
    }
}
