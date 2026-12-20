import AppKit
import OSLog
import PilotCore
import SwiftUI

let canvasLog = Logger(subsystem: "dev.banozz.pilot", category: "canvas")

/// One canvas's window in the canvas process (spec canvas T3): its name in the title bar, typed over to rename it; the
/// canvas; the toolbar at the bottom; the footer at the bottom right (the zoom, whether it is saved, ⌘K). SuperCmd's
/// size (800 to 1200 by 600 to 900, 200 pt short of the screen, at least 640 × 480), a normal window, never on top;
/// macOS full screen on the green button or ⌃⌘F (coordinator pick for Q1, overnight 2026-12-19). Saved 1.5 s after the
/// last change, and before it closes: Esc with nothing picked, ⌘W, the close button.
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
        chrome.zoom = canvas.viewport.zoom
        chrome.tool = canvas.tool
        chrome.readOnly = !file.writable
        addChrome(to: content)
        canvas.onChange = { [weak self] in self?.edited() }
        canvas.onEscape = { [weak self] in self?.window.performClose(nil) }
        canvas.onToolChange = { [weak self] in self?.chrome.tool = self?.canvas.tool ?? .pen }
        window.center()
        window.makeFirstResponder(canvas)
    }

    private func addChrome(to content: NSView) {
        let look = Look.shared
        let bar = NSHostingView(rootView: AnyView(CanvasToolbar(model: canvas.model, chrome: chrome) { [weak self] in self?.act($0) }
            .styled(.hud, look: look).pilotTheme(look: look)))
        let footer = NSHostingView(rootView: AnyView(CanvasFooter(chrome: chrome) { [weak self] in self?.act($0) }
            .styled(.hud, look: look).pilotTheme(look: look)))
        let title = NSHostingView(rootView: AnyView(CanvasTitle(chrome: chrome) { [weak self] in self?.rename(to: $0) }
            .styled(.hud, look: look).pilotTheme(look: look)))
        for view in [bar, footer, title] {
            view.sizingOptions = .intrinsicContentSize
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            bar.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -16),
            footer.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -14),
            footer.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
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
        case .actions: CanvasActions.show(for: self)
        case .copyImage: copyImage()
        case .exportImage: exportImage()
        case .style(let style): setStyle(style)
        case .keepStyle: keepStyle()
        case .showInFinder: NSWorkspace.shared.activateFileViewerSelecting([url])
        case .trash: CanvasRole.say(["event": "trash", "id": file.id]); window.performClose(nil)
        case .newCanvas: CanvasRole.say(["event": "new"])
        case .canvases: CanvasRole.say(["event": "canvases"])
        }
        if window.firstResponder !== canvas, canvas.model.typing == nil { window.makeFirstResponder(canvas) }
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

    private func edited() {
        chrome.zoom = canvas.viewport.zoom
        guard current.marks != written.marks || current.style != written.style || current.view != written.view else { return }
        chrome.state = .unsaved
        saveTimer?.invalidate()
        saveTimer = Timer.scheduledTimer(withTimeInterval: Self.saveDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.save() }
        }
    }

    /// Writes the canvas when it changed since the last write, then its small picture for the launcher; false when the
    /// write failed (the footer says Not saved, and the window stays).
    @discardableResult
    func save() -> Bool {
        saveTimer?.invalidate()
        saveTimer = nil
        canvas.commitText()
        var now = current
        guard now != written else { chrome.state = .saved; return true }
        guard file.writable else { chrome.state = .readOnly; return false }
        now.edited = Date()
        do {
            try store.save(now, to: url)
        } catch {
            canvasLog.error("canvas: not saved: \(error.localizedDescription, privacy: .public)")
            chrome.state = .failed
            return false
        }
        file = now
        written = now
        chrome.state = .saved
        writePreview(now)
        onSaved?(url)
        return true
    }

    /// The launcher's small picture, at most 480 px, off the main thread; a failure only logs.
    private func writePreview(_ file: CanvasFile) {
        let store = store, ground = canvas.ground
        let job = Unchecked((file, ground))
        Task.detached(priority: .utility) {
            let (file, ground) = job.value
            guard let picture = CanvasRender.picture(file, picture: ground, scale: 1, maxSide: 480), let png = CanvasRender.png(picture) else { return }
            try? FileManager.default.createDirectory(at: store.previews, withIntermediateDirectories: true)
            try? png.write(to: store.preview(file.id), options: .atomic)
        }
    }

    /// The title typed over: the file renamed, as `pilot canvas rename` does through this window.
    @discardableResult
    func rename(to title: String) -> Bool {
        guard save() else { return false }
        guard let entry = store.list().first(where: { $0.id == file.id }) else { return false }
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
        canvas.setStyle(style, ground: CanvasRender.groundPicture(style, in: store))
        window.appearance = NSAppearance(named: style.dark ? .darkAqua : .aqua)
        chrome.style = style
    }

    /// A picture as Custom's page: copied into the canvases' pictures/ under a free name, so the canvas keeps it.
    func usePicture(_ from: URL) {
        do {
            try FileManager.default.createDirectory(at: store.pictures, withIntermediateDirectories: true)
            let ext = from.pathExtension.isEmpty ? "png" : from.pathExtension.lowercased()
            let name = "\(file.id)-\(Int(Date().timeIntervalSince1970)).\(ext)"
            try FileManager.default.copyItem(at: from, to: store.pictures.appending(path: name))
            var style = canvas.style
            style.look = .custom
            style.picture = name
            setStyle(style)
        } catch {
            chrome.say("The picture was not added")
        }
    }

    /// "Use for new canvases": the style kept beside the canvases.
    func keepStyle() {
        do { try store.keep(canvas.style); chrome.say("New canvases use \(canvas.style.look.name)") } catch { chrome.say("Not kept") }
    }

    // MARK: Pictures

    /// The canvas as a picture at the screen's pixels, off the main thread.
    func picture() async -> CGImage? {
        let job = Unchecked((current, canvas.ground, window.backingScaleFactor))
        return await Task.detached(priority: .userInitiated) {
            let (file, ground, scale) = job.value
            return CanvasRender.picture(file, picture: ground, scale: scale)
        }.value
    }

    func copyImage() {
        Task {
            guard let image = await picture(), let png = CanvasRender.png(image) else { return chrome.say("Not copied") }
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
        // A canvas that did not save keeps its window: closing would lose it.
        guard save() || !file.writable else {
            chrome.say("Not saved: the window stays open")
            return false
        }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        onClosed?()
    }

    func windowDidResize(_ notification: Notification) { chrome.zoom = canvas.viewport.zoom }
}

/// What the window's chrome shows, apart from the editor's own model.
@Observable @MainActor
final class CanvasChrome {
    enum State: Equatable { case saved, unsaved, failed, readOnly }
    var title = ""
    var zoom: CGFloat = 1
    var state = State.saved
    var tool = CanvasTool.pen
    var style = CanvasStyle.standard
    var readOnly = false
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
        case .saved: "Saved"
        case .unsaved: "Editing"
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
            if let hint = chrome.hint { EditorHint(text: hint) }
            HStack(spacing: 6) {
                HStack(spacing: 0) {
                    ForEach(CanvasView.tools, id: \.self) { t in
                        Button { act(.tool(t)) } label: { CanvasToolCap(tool: t, picked: chrome.tool == t) }
                            .buttonStyle(.plain).help("\(t.name)  \(t.key)")
                            .accessibilityLabel(t.name).accessibilityAddTraits(chrome.tool == t ? .isSelected : [])
                    }
                }
                EditorRule().padding(.horizontal, 4)
                Swatches(palette: model.palette, picked: model.colourIndex(of: model.tool)) { act(.colour($0)) }
                EditorRule().padding(.horizontal, 4)
                HStack(spacing: 2) {
                    cap("arrow.uturn.backward", "Undo", "⌘Z", .undo).disabled(!model.document.canUndo)
                    cap("arrow.uturn.forward", "Redo", "⇧⌘Z", .redo).disabled(!model.document.canRedo)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .editorPill(radius: \.pop)
        }
    }

    private func cap(_ symbol: String, _ label: String, _ keys: String, _ action: CanvasWindowController.Action) -> some View {
        Button { act(action) } label: { ActionCap(symbol: symbol, label: label) }.buttonStyle(.plain).help("\(label)  \(keys)")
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

/// The footer: − zoom +, whether it is saved, and the actions on ⌘K.
struct CanvasFooter: View {
    @Environment(\.style) private var style
    let chrome: CanvasChrome
    let act: (CanvasWindowController.Action) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button { act(.zoomOut) } label: { Image(systemName: "minus") }.buttonStyle(.plain).help("Zoom out  ⌘−")
            Button { act(.fit) } label: { Text("\(Int((chrome.zoom * 100).rounded()))%").monospacedDigit().frame(minWidth: 40) }
                .buttonStyle(.plain).help("Fit every mark  ⇧1 · 100%  ⌘0")
            Button { act(.zoomIn) } label: { Image(systemName: "plus") }.buttonStyle(.plain).help("Zoom in  ⌘=")
            EditorRule().padding(.horizontal, 2)
            Text(chrome.stateLine).foregroundStyle(chrome.state == .failed ? Color(Paint(EditorModel.red)) : style.color(\.text3))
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
    let rename: (String) -> Void
    @State private var typed = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Untitled", text: $typed)
            .textFieldStyle(.plain)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(style.color(\.text))
            .frame(width: 260)
            .focused($focused)
            .onAppear { typed = chrome.title }
            .onChange(of: chrome.renaming) { _, now in if now { focused = true; chrome.renaming = false } }
            .onChange(of: chrome.title) { _, now in typed = now }
            .onSubmit { if typed != chrome.title { rename(typed) } }
            .onChange(of: focused) { _, now in if !now, typed != chrome.title { rename(typed) } }
            .help("The canvas's name: type to rename it")
    }
}
