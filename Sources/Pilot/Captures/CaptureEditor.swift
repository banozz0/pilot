import AppKit
import Clipboard
import OSLog
import PilotCore
import PilotTiler
import SwiftUI
import UniformTypeIdentifiers

/// The capture editor (spec `capture.html` CP6, CP7; Q158: it opens after every capture; C, Two modes, Sven Q238, capture
/// editor round 1): the top bar with Cancel, undo, redo and delete, the Mark up / Frame switch, More, Copy and Done; the
/// capture on the solid sunken ground; under it Mark up's options strip and dock of named tools, or Frame's strip of
/// looks and fills. Done copies the marked-up capture and writes it over the file the capture was saved to; ⌘C copies
/// and ⌘S saves a copy beside it without closing; Escape (twice when there are marks) and Cancel leave the capture as
/// taken. The marks are flattened, encoded and written off the main thread.
@MainActor
enum CaptureEditor {
    /// The open editors by their capture: the file, or the picture when it was not saved. One editor a capture at most.
    private static var open: [String: EditorPanel] = [:]
    /// False in tests: the panel is made, never ordered onto Sven's screen.
    static var onScreen = true

    static func key(file: URL?, image: CGImage) -> String { file?.standardizedFileURL.path ?? "image:\(ObjectIdentifier(image).hashValue)" }

    /// How many editors are open, for tests.
    static var openCount: Int { open.count }
    static func isOpen(file: URL) -> Bool { open[file.standardizedFileURL.path] != nil }
    #if DEBUG
    /// The open editor's model for `file`, for tests.
    static func model(file: URL) -> EditorModel? { open[file.standardizedFileURL.path]?.model }
    #endif
    nonisolated static let log = Logger(subsystem: "dev.banozz.pilot", category: "captures")

    /// Opens the editor on `image` (`scale` pixels a point), saved at `file`, over the area captured (else over the pointer)
    /// and sized to it (EditorLayout.placement);
    /// `backdrop` frames it from the start (Every capture's look, C11; Add a capture's, C8), one undo step. `original`: the
    /// file is a picture of Sven's the image viewer opened, not a capture: Done asks before writing over it, Save a copy
    /// the default (Q158), and nothing it writes joins the capture history. `key` names an unsaved picture's editor when
    /// each open decodes a new image of it (a clipboard copy's id, Q240); else the file, or the image itself.
    static func show(_ image: CGImage, scale: CGFloat, file: URL?, capture: PilotCapture, backdrop: Backdrop? = nil, original: Bool = false,
                     key given: String? = nil) {
        let key = given ?? key(file: file, image: image)
        if let panel = open[key] {
            // That capture's editor is open already: it comes to the front, no second one.
            if onScreen { panel.inFront() }
            return
        }
        MarkupRenderer.forgetBlurs()
        let look = Look.shared
        let tokens = look.chromeTokens(.hud)
        // Made on the screen it was cut from when that is still held (P77), so Crop can pull past the capture's edge.
        let history = CaptureHistoryStore.shared
        let model = EditorModel(image: image, scale: scale, accent: tokens.colors.accent.rgb, dark: tokens.dark, ground: tokens.colors.canvas.rgb,
                                screen: history.grab(for: file))
        if let backdrop { model.setBackdrop(backdrop.resolved(for: image)) }
        // It opens on Select, so a stray click draws nothing (Sven after build 82); the overlay's markup keeps the arrow.
        model.pick(.select)
        // Drags snap to edges, marks and the centre (C3, C7).
        model.snaps = true
        // Over the area captured when its screen is held, else over the pointer (the middle of a screen split in two tiles
        // is their seam); inside the part the tiler lays windows in, clear of the top bar and the dock (Sven, 2026-12-08).
        let taken = model.screen?.takenOnScreen(primary: NSScreen.screens.first?.frame.height ?? 0)
        let at = taken.map { CGPoint(x: $0.midX, y: $0.midY) } ?? NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(at) } ?? NSScreen.main
        let usable = screen.map { TilerArea.usable(on: $0) ?? $0.visibleFrame } ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        // It opens in Mark up: marking is the first job (C).
        _ = sizeWatch
        let least = EditorLayout.least
        let placed = EditorLayout.placement(content: model.stage.size, over: taken ?? CGRect(origin: at, size: .zero), in: usable, tokens: tokens, least: least,
                                            saved: EditorLayout.saved(sizeKey))
        let size = placed.size
        let panel = EditorPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel, .resizable],
                                backing: .buffered, defer: false)
        panel.minSize = least
        panel.model = model
        // Every closure the model, the view and the panel keep holds the model and the panel weakly, so a closed editor
        // frees its model and, with it, the capture and its screen (P77).
        let finish: (EditorModel.Outcome) -> Void = { [weak panel, weak model] outcome in
            guard let panel, let model else { return }
            Task { @MainActor in await act(outcome, model: model, file: file, capture: capture, panel: panel, original: original) }
        }
        model.finish = finish
        model.readText = { [weak model] in
            Task { @MainActor in
                guard let model, let image = await model.export() else { return }
                let lines = await PilotCapture.read(image, scale: scale, with: capture.reader)
                if !lines.isEmpty {
                    capture.pasteboard.clearContents()
                    capture.pasteboard.setString(ReadLines.copied(lines), forType: .string)
                }
                model.showRead(lines)
            }
        }
        model.readCapture = { await CaptureText.read(image, scale: scale, with: capture.reader) }
        // The part kept of the screen it was cut from, read in memory (pilot-text takes it on stdin) once it reaches past the
        // capture: never the rest of the display.
        if let grab = model.screen {
            model.readScreen = { part in
                let px = CGRect(x: part.minX * grab.scale, y: part.minY * grab.scale, width: part.width * grab.scale, height: part.height * grab.scale).integral
                guard let cut = grab.image.cropping(to: px) else { return nil }
                return await CaptureText.read(cut, scale: grab.scale, with: capture.reader)
            }
        }
        model.copyColour = { text in
            capture.pasteboard.clearContents()
            capture.pasteboard.setString(text, forType: .string)
        }
        let glass = look.material(on: .hud) == .glass
        let view = CaptureEditorView(model: model, save: { [weak model] in finish(.saveCopy); model?.say("Saved a copy") },
                                     copy: { [weak model] in finish(.copy); model?.say("Copied") }, pin: { finish(.pin) }, cancel: { finish(.cancel) },
                                     done: { finish(.done) },
                                     ask: { [weak model] in Task { @MainActor in if let image = await model?.export() { CaptureAskAI.ask(image) } } },
                                     drag: { [weak model] in dragOut(model, file: file) },
                                     add: { [weak model, weak panel] url, direction in
                                         guard let model, let panel else { return }
                                         Task { @MainActor in await add(url, direction, model: model, capture: capture, panel: panel) }
                                     }, glass: glass)
        let host = NSHostingView(rootView: view.styled(.hud, look: look).pilotTheme(look: look))
        host.frame = CGRect(origin: .zero, size: size)
        // Look's Glass behind the editor, as behind the video editor and the HUD (solid with Glass off); the
        // pills stand on it.
        let backdrop = MaterialBackdrop(content: host, cornerRadius: tokens.radii.pop)
        backdrop.show(look.material(on: .hud), tint: look.glassTint(tokens.color(\.panel)))
        panel.contentView = backdrop
        panel.armEdgeBand()
        panel.appearance = look.appearance(for: .hud)
        panel.setFrameOrigin(placed.origin)
        open[key] = panel
        // Its grab is held while this editor is open.
        history.holdGrab(file)
        panel.file = file
        guard onScreen else { return }
        panel.alphaValue = 0
        panel.inFront()
        // The chrome comes in fast, under the 165 ms budget for showing the editor.
        NSAnimationContext.runAnimationGroup { $0.duration = 0.15; panel.animator().alphaValue = 1 }
        log.notice("editor open: \(Int(model.size.width))×\(Int(model.size.height)) pt in a \(Int(size.width))×\(Int(size.height)) window")
    }

    /// Where the size the editor was last dragged to is kept.
    static let sizeKey = "capture.editorSize"
    /// A size the editor is dragged to is the most it opens at from then on; a smaller capture gets a smaller window.
    private static let sizeWatch = EditorLayout.watchSize(of: EditorPanel.self, key: sizeKey)

    /// How Done on a picture the viewer opened is answered: a copy beside it, the original replaced, or back to editing.
    enum SaveChoice { case copy, replace, cancel }

    /// Done's question on a picture the viewer opened (`replaceable`: its type can be written and it has one frame); a
    /// test answers it instead.
    static var askSave: (URL, _ replaceable: Bool) -> SaveChoice = { file, replaceable in
        let alert = NSAlert()
        alert.messageText = "Save your mark-up?"
        alert.informativeText = replaceable ? "Save a Copy keeps \(file.lastPathComponent) as it is and saves the mark-up beside it."
            : "\(file.lastPathComponent) can’t be replaced in its own format, so the mark-up is saved beside it."
        alert.addButton(withTitle: "Save a Copy")
        if replaceable { alert.addButton(withTitle: "Replace Original") }
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .copy
        case .alertSecondButtonReturn where replaceable: return .replace
        default: return .cancel
        }
    }

    /// Does what the editor asked: copy, save a copy, Done (copy, write over the capture's file, close), or Cancel. Done
    /// writes in the file's own type (a JPEG stays JPEG bytes), PNG only where that type cannot be written. On a picture the
    /// viewer opened (`original`), Done asks first: Save a Copy closes the editor with the mark-up beside it, Replace writes
    /// over the file; nothing it writes joins the capture history.
    private static func act(_ outcome: EditorModel.Outcome, model: EditorModel, file: URL?, capture: PilotCapture, panel: EditorPanel,
                            original: Bool) async {
        if outcome == .cancel { return close(panel) }
        if outcome == .pin {
            // The pin takes the canvas's place: its top left where the capture's is.
            let top = CGPoint(x: panel.frame.minX + model.room.minX + model.origin.x, y: panel.frame.maxY - model.room.minY - model.origin.y)
            close(panel)
            guard let image = await model.export() else { return }
            Pins.pin(image, scale: model.scale, topLeft: top)
            return
        }
        // Done answered Save a Copy: a copy beside the file, as ⌘S writes, then the editor closes as Done.
        var copyInstead = false
        if outcome == .done {
            if original, let file {
                switch askSave(file, ViewerImages.replaceable(file)) {
                case .cancel: return
                case .copy: copyInstead = true
                case .replace: break
                }
            }
            close(panel)
            // Written over below: the screen it was cut from and a thumbnail's picture are older than the file then, so
            // neither opens again (an uncrop would bring back what a redaction covered). Let go before the write, so nothing
            // can reopen the pre-Done screen meanwhile; a thumbnail goes, Show again reads the file.
            if let file {
                CaptureHistoryStore.shared.forgetGrab(file)
                CaptureThumbnails.dismiss(showing: file)
            }
        }
        guard let image = await model.export() else { return capture.tell("The marked-up capture could not be drawn.", nil) }
        let scale = model.scale, folder = capture.store.folder(.capture), still = Unchecked(image)
        let besides = outcome == .saveCopy || copyInstead
        let written: (png: Data?, url: URL?) = await Task.detached(priority: .userInitiated) {
            guard let png = PilotCapture.png(still.value, scale: scale) else { return (nil, nil) }
            if besides { return (png, PilotCapture.write(png, near: file, in: folder, suffix: " edited")) }
            guard outcome == .done else { return (png, nil) }
            if let file {
                let own = ViewerImages.replaceable(file) ? ViewerImages.encode(still.value, scale: scale, like: file) : nil
                if let data = own ?? (original ? nil : png), (try? data.write(to: file, options: .atomic)) != nil { return (png, file) }
                if original { return (png, nil) }
            }
            return (png, PilotCapture.write(png, near: nil, in: folder, suffix: ""))
        }.value
        guard let png = written.png else { return capture.tell("The marked-up capture could not be encoded.", nil) }
        if let url = written.url {
            if !original { CaptureHistoryStore.shared.note(url, madeFrom: file) }
            ImageViewer.changed(url)
        }
        if outcome != .saveCopy {
            capture.pasteboard.clearContents()
            capture.pasteboard.setData(png, forType: .png)
        }
        if outcome == .done {
            let url = written.url, name = (url ?? file)?.lastPathComponent ?? ""
            let said = !original ? "Copied, and saved to \(PilotCapture.shortPath(folder))"
                : copyInstead ? "Copied, and saved as \(name)" : "Copied, and saved over \(name)"
            capture.tell(url == nil ? (copyInstead || !original ? "Copied, but not saved." : "Copied, but \(name) was not replaced.") : said,
                         url.map { url in HUD.TipAction(title: "Show") { NSWorkspace.shared.activateFileViewerSelecting([url]) } })
        } else if outcome == .saveCopy, written.url == nil {
            model.say("The copy was not saved")
        }
    }

    /// The Drag cap's item (P70, Snapzy's Drag to app): the export, backdrop and all, as a PNG file named after the capture,
    /// drawn and written off the main thread only when the app it is dropped on asks for it.
    private static func dragOut(_ model: EditorModel?, file: URL?) -> NSItemProvider {
        let provider = NSItemProvider()
        let stem = file?.deletingPathExtension().lastPathComponent ?? "Capture"
        provider.suggestedName = stem
        provider.registerFileRepresentation(forTypeIdentifier: UTType.png.identifier, fileOptions: [], visibility: .all) { done in
            Task { @MainActor in
                guard let model, let image = await model.export() else { return done(nil, false, CocoaError(.fileWriteUnknown)) }
                let scale = model.scale, still = Unchecked(image)
                let url = FileManager.default.temporaryDirectory.appending(path: "Pilot drags/\(UUID().uuidString)/\(stem).png")
                let written = await Task.detached(priority: .userInitiated) { () -> Bool in
                    guard let png = PilotCapture.png(still.value, scale: scale) else { return false }
                    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    return (try? png.write(to: url)) != nil
                }.value
                done(written ? url : nil, false, written ? nil : CocoaError(.fileWriteUnknown))
            }
            return nil
        }
        return provider
    }

    /// Add a capture (C8): this capture as marked (its crop and capture marks; the backdrop and its marks left out) and the
    /// picture at `url` beside it or under it, one card, saved as a new capture and opened in its own editor in this one's
    /// backdrop. This editor closes; its capture's file stays as it was.
    private static func add(_ url: URL, _ direction: CombineLayout.Direction, model: EditorModel, capture: PilotCapture, panel: EditorPanel) async {
        model.commitText()
        model.commitCrop()
        var bare = model.document
        bare.setBackdrop(nil)
        let scale = model.scale, job = Unchecked((model.image, bare, model.screen?.image))
        let joined = await Task.detached(priority: .userInitiated) { () -> Unchecked<CGImage>? in
            let (image, document, screen) = job.value
            guard let mine = document.edited ? MarkupRenderer.flatten(image, document, scale: scale, screen: screen) : image,
                  let other = Pins.load(url)?.0 else { return nil }
            return CombineLayout.draw([mine, other], direction: direction, gap: 0).map(Unchecked.init)
        }.value?.value
        guard let joined else { return model.say("Pilot cannot read \(url.lastPathComponent)") }
        let backdrop = model.backdrop
        close(panel)
        let file = await capture.save(joined, scale: scale, tip: false)
        show(joined, scale: scale, file: file, capture: capture, backdrop: backdrop)
    }

    /// Every editor closed, its edits dropped; for tests.
    static func closeAll() { open.values.forEach(close) }

    private static func close(_ panel: EditorPanel) {
        panel.orderOut(nil)
        panel.contentView = nil
        panel.model = nil
        CaptureHistoryStore.shared.releaseGrab(panel.file)
        open = open.filter { $0.value !== panel }
        MarkupRenderer.forgetBlurs()
        BackdropPanel.forgetSubject()
        if open.isEmpty, VideoEditor.openCount == 0 { BackdropLibrary.shared.forget() }
    }
}

/// The editor's window sizes: the bars from the style's control height, a 16-point margin round the capture, and never
/// narrower than its tools need. The video editor opens at one size (Sven on build 76); the capture editor opens sized to
/// its capture, over the area captured, up to that size (`placement`, Sven 2026-12-08).
enum EditorLayout {
    static let margin: CGFloat = 16
    /// The narrowest window (C): the top bar, Mark up's dock of fourteen named tools with Text's options over it, and
    /// Frame's row of fill kinds, sliders and ratio fit it in every style (CaptureEditorBarWidth).
    static let minWidth: CGFloat = 1120
    /// The lowest: the room keeps about 500 points with Frame's strip under it.
    static let minHeight: CGFloat = 720

    static func bar(_ s: StyleTokens) -> CGFloat { s.density.control + 16 }
    static func foot(_ s: StyleTokens) -> CGFloat { s.density.control + 12 }
    /// Mark up's dock: a named tool and the pill round it.
    static func dock(_ s: StyleTokens) -> CGFloat { DockTool.height(s) + 12 }
    /// What sits under the room: Mark up's options row, the dock and the margin to the window's edge, or Frame's strip
    /// and its hairline.
    static func under(_ s: StyleTokens, framing: Bool) -> CGFloat { framing ? FrameStrip.height(s) + 1 : foot(s) + 4 + dock(s) + 12 }

    /// The size an editor opens at on a screen whose visible frame is `room`: the one it was last dragged to (`saved`), else
    /// 70 % of the screen up to 1600 × 1050; never under `least`, never past the screen. The capture is fitted inside.
    static func opening(room: CGSize, least: CGSize, saved: CGSize? = nil) -> CGSize {
        func side(_ room: CGFloat, _ least: CGFloat, _ most: CGFloat, _ saved: CGFloat?) -> CGFloat {
            min(room - 40, max(least, saved ?? min(most, room * 0.7)))
        }
        return CGSize(width: side(room.width, least.width, 1600, saved?.width), height: side(room.height, least.height, 1050, saved?.height))
    }

    /// The capture editor's frame in AppKit's coordinates (Sven, 2026-12-08: it opened across two tiled windows): big
    /// enough to show `content` (the capture, in points) at actual size with its bars and margin, from `least` up to the
    /// size `opening` gives `usable`; centred on `taken`, the area captured, else on `usable`; and kept inside `usable`,
    /// the screen less the top bar and the dock.
    static func placement(content: CGSize, over taken: CGRect?, in usable: CGRect, tokens: StyleTokens, least: CGSize = least,
                          saved: CGSize? = nil) -> CGRect {
        let most = opening(room: usable.size, least: least, saved: saved)
        let tall = bar(tokens) + 1 + max(under(tokens, framing: false), under(tokens, framing: true)) + 2 * margin
        let size = CGSize(width: min(most.width, max(least.width, content.width + 2 * margin)),
                          height: min(most.height, max(least.height, content.height + tall)))
        let centre = taken.map { CGPoint(x: $0.midX, y: $0.midY) } ?? CGPoint(x: usable.midX, y: usable.midY)
        func axis(_ c: CGFloat, _ length: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat { max(low, min(high - length, c - length / 2)) }
        return CGRect(x: axis(centre.x, size.width, usable.minX, usable.maxX), y: axis(centre.y, size.height, usable.minY, usable.maxY),
                      width: size.width, height: size.height)
    }

    /// The capture editor's smallest window, in either mode, so a switch never resizes it.
    static let least = CGSize(width: minWidth, height: minHeight)

    /// The size kept under `key` by `watchSize`, if the editor was ever dragged to one.
    static func saved(_ key: String, defaults: UserDefaults = .pilot()) -> CGSize? {
        (defaults.array(forKey: key) as? [Double]).flatMap { $0.count == 2 ? CGSize(width: $0[0], height: $0[1]) : nil }
    }

    /// Keeps the size a window of `kind` is dragged to under `key`, for every one opened from now on.
    static func watchSize(of kind: NSWindow.Type, key: String, defaults: UserDefaults = .pilot()) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: NSWindow.didEndLiveResizeNotification, object: nil, queue: .main) { note in
            // Posted on the main queue.
            nonisolated(unsafe) let window = note.object as? NSWindow
            guard let size = MainActor.assumeIsolated({ window.flatMap { type(of: $0) == kind ? $0.frame.size : nil } }) else { return }
            defaults.set([Double(size.width), Double(size.height)], forKey: key)
        }
    }

    /// The most a picture is zoomed, and the keys' and buttons' grid, 25 % a step (Sven on build 67, P46); the fit is the
    /// bottom step.
    static let zoomMost: CGFloat = 8
    static let zoomStep: CGFloat = 0.25

    /// `o`, a picture's top left in its room, kept so the picture (`content` big) covers the room on each axis it is larger
    /// than and is centred on each it fits.
    static func clamp(_ o: CGPoint, content: CGSize, room: CGSize) -> CGPoint {
        func axis(_ v: CGFloat, _ length: CGFloat, _ room: CGFloat) -> CGFloat {
            length <= room ? (room - length) / 2 : min(0, max(room - length, v))
        }
        return CGPoint(x: axis(o.x, content.width, room.width), y: axis(o.y, content.height, room.height))
    }

    /// The zoom that shows all of `capture` inside `space`, from 10 % to actual size.
    static func fit(_ capture: CGSize, inside space: CGSize) -> CGFloat {
        max(0.1, min(1, space.width / max(capture.width, 1), space.height / max(capture.height, 1)))
    }

}

/// The editor's panel: it takes the keys without activating Pilot, and hands them to the model first, so 1 to 0, C, F,
/// ⌘Z, ⌘C, ⌘S, ⌘+, ⌘−, ⌘0, Return, Delete and Escape work wherever the pointer is; while text is typed the field gets
/// them. Over the capture's room a pinch and ⌘-scroll zoom about the pointer, and a plain scroll moves the capture.
final class EditorPanel: NSPanel, BorderedWindow, EdgeBandWindow {
    var model: EditorModel?
    /// The capture's file, whose grab the editor holds while it is open (P77).
    var file: URL?

    override var canBecomeKey: Bool { true }

    var edgeUnder: FaceEdges?

    /// Key, and in front of the active app's windows: Pilot is not active when the editor opens (Hyper+Shift+E in
    /// Chrome), and makeKeyAndOrderFront alone left it under Chrome's window (Sven, 2026-12-08).
    func inFront() {
        makeKeyAndOrderFront(nil)
        orderFrontRegardless()
        // Reordered after the key change: the border is stacked over it again.
        raised()
    }

    /// As every Pilot pop-up (KeyPanel): clear, on every Space, kept while Pilot is inactive, no window-server shadow.
    override init(contentRect: NSRect, styleMask: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
        hasShadow = false
        isOpaque = false
        backgroundColor = .clear
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .mouseMoved, let model { MainActor.assumeIsolated { model.traceLoupe(.move, pointer: event.locationInWindow) } }
        if takesEdge(event) { return }
        if event.type == .keyDown, let model, let key = Self.key(event), MainActor.assumeIsolated({ model.key(key) }) { return }
        if event.type == .scrollWheel || event.type == .magnify, let model, let height = contentView?.bounds.height,
           MainActor.assumeIsolated({ model.zoom(event, at: CGPoint(x: event.locationInWindow.x, y: height - event.locationInWindow.y)) }) { return }
        // The canvas's drag gesture sees no click count: a double-click on a text types into it again.
        if event.type == .leftMouseDown, let model { MainActor.assumeIsolated { model.clicks = event.clickCount } }
        super.sendEvent(event)
        if event.type == .leftMouseDown { raised() }
    }

    static func key(_ event: NSEvent) -> EditorModel.Key? {
        switch Int64(event.keyCode) {
        case KeyCode.escape: return .escape
        case 36, 76: return .enter
        case 51, 117: return .delete
        default:
            guard let c = event.charactersIgnoringModifiers, !c.isEmpty else { return nil }
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard !flags.contains(.control) else { return nil }
            // Option alone only with a digit: Option+number picks a tool, while a text is typed too.
            if flags.contains(.option) {
                guard !flags.contains(.command), Int(c) != nil else { return nil }
                return .char(c, option: true)
            }
            return .char(c, command: flags.contains(.command), shift: flags.contains(.shift))
        }
    }
}

/// C, Two modes (Sven, Q238): the top bar along the top, `EditorLayout.bar` high over a hairline; the room with the
/// capture centred on the solid sunken ground (on Glass too, so the capture never melts into the desktop); under it Mark
/// up's options row and tool dock on the same ground, or Frame's strip on the bar's face. On Glass the top bar and Frame's
/// strip stand on the window's glass.
struct CaptureEditorView: View {
    @Environment(\.style) private var style
    let model: EditorModel
    var save: () -> Void = {}
    var copy: () -> Void = {}
    var pin: () -> Void = {}
    var cancel: () -> Void = {}
    var done: () -> Void = {}
    var ask: () -> Void = {}
    var drag: (() -> NSItemProvider)?
    /// Add a capture (C8): the picked file and how the two sit.
    var add: ((URL, CombineLayout.Direction) -> Void)?
    /// Glass is behind the editor (its window's MaterialBackdrop): the bars carry no fill over it.
    var glass = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: style.radii.pop, style: .continuous)
        VStack(spacing: 0) {
            EditorTopBar(model: model, save: save, copy: copy, pin: pin, ask: ask, cancel: cancel, done: done, drag: drag, add: add)
                .frame(height: EditorLayout.bar(style))
                .background { if !glass { style.color(\.panel) } }
            style.color(\.line).frame(height: 1)
            EditorCanvas(model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(style.color(\.sunken))
                .overlay(alignment: .bottom) { if let hint = model.hint { EditorHint(text: hint).padding(.bottom, 18) } }
                // Over the rows under it, so the colour picker's loupe is whole at the capture's edge.
                .zIndex(1)
            if model.panelOpen {
                VStack(spacing: 0) {
                    style.color(\.line).frame(height: 1)
                    FrameStrip(model: model)
                }
                .frame(height: EditorLayout.under(style, framing: true))
                .background { if !glass { style.color(\.panel) } }
            } else {
                VStack(spacing: 4) {
                    EditorFooter(model: model).frame(height: EditorLayout.foot(style))
                    ToolDock(model: model).frame(height: EditorLayout.dock(style))
                }
                .padding(.horizontal, 12).padding(.bottom, 12)
                .frame(height: EditorLayout.under(style, framing: false), alignment: .top)
                .frame(maxWidth: .infinity)
                .background(style.color(\.sunken))
            }
        }
        .clipShape(shape)
        .overlay {
            if !glass { shape.strokeBorder(style.color(\.line2)) }
        }
        // More's Add a capture lists History's newest captures.
        .onAppear { if add != nil { BackdropLibrary.shared.load() } }
    }
}

/// The capture with its marks on its room, drawn by the same renderer the export uses at the model's zoom; a drag on the
/// capture draws with the picked tool. The screen it was cut from (P77) shows round it only while cropping, dimmed, so an
/// uncrop can reach it (C, Sven Q238); the backdrop's marks draw on the backdrop's canvas, outside the capture's spot.
struct EditorCanvas: View {
    @Environment(\.style) private var style
    let model: EditorModel
    /// The press under way: true on the capture, false when it began off it and draws nothing; nil with none.
    @State private var press: Bool?
    @FocusState private var typing: Bool
    /// The field's caret: where a text typed into again was clicked.
    @State private var selection: TextSelection?

    var body: some View {
        let size = model.size, zoom = model.zoom, origin = model.origin
        Canvas { ctx, _ in
            ctx.translateBy(x: origin.x, y: origin.y)
            ctx.scaleBy(x: zoom, y: zoom)
            let stage = model.stage, source = model.source
            ctx.translateBy(x: -stage.minX, y: -stage.minY)
            // Off Crop the room shows only the stage: never the screen round it.
            if model.tool != .crop { ctx.clip(to: Path(stage)) }
            let ring = ctx
            // Where the backdrop's marks and the chrome draw: the document's points, over the capture and its backdrop.
            var top = ctx
            if let backdrop = model.framed { frame(&ctx, top: &top, backdrop) }
            ctx.draw(Image(decorative: source, scale: model.scale), in: CGRect(origin: .zero, size: size))
            let marks = shown(), capture = marks.filter { $0.layer == .capture }, onBackdrop = marks.filter { $0.layer == .backdrop }
            ctx.withCGContext { cg in MarkupRenderer.draw(capture, in: cg, image: source, scale: model.scale, size: size) }
            if !onBackdrop.isEmpty { top.withCGContext { cg in MarkupRenderer.draw(onBackdrop, in: cg, image: source, scale: model.scale, size: size) } }
            chrome(&top, size: size)
            if case .read(let lines) = model.reading { boxes(&ctx, lines, size: size) }
            ring.stroke(Path(stage.insetBy(dx: 0.5 / zoom, dy: 0.5 / zoom)),
                        with: .color(Color(hex: style.dark ? 0xFFFFFF : 0x000000, opacity: 0.1)), lineWidth: 1 / zoom)
        }
        .clipped()
        .overlay(alignment: .topLeading) { field }
        .overlay(alignment: .topLeading) { CropSizeChip(model: model).allowsHitTesting(false) }
        .overlay(alignment: .topLeading) { LoupeLayer(model: model).allowsHitTesting(false) }
        .pointerVisibility(model.loupeShown ? .hidden : .automatic)
        .pointerStyle(model.hoverGrip?.pointer)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { g in
            let flags = NSEvent.modifierFlags
            switch press {
            case nil:
                // A handle can sit just off the capture, and a crop can start anywhere round it, on the screen round the
                // capture too.
                let at = point(g.location)
                press = model.shown.contains(g.location) || model.tool == .crop || model.grip(at: at) != nil
                if press == true { model.begin(at, shift: flags.contains(.shift)) }
            case true?: model.drag(point(g.location), shift: flags.contains(.shift), option: flags.contains(.option))
            case false?: break
            }
        }.onEnded { g in
            let flags = NSEvent.modifierFlags
            if press == true { model.end(point(g.location), shift: flags.contains(.shift), option: flags.contains(.option)) }
            press = nil
        })
        .onContinuousHover { phase in
            // Off the capture too: a handle can sit past its edge; the ruler and the colour picker read nothing there.
            if case .active(let at) = phase { model.hover(point(at)) } else { model.hover(nil) }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.setRoom($0) }
        .onChange(of: model.typing) {
            // From one text straight to another the field keeps the keyboard: its caret moves now; else once it has it.
            if typing { placeCaret() }
            typing = model.typing != nil
        }
        .onChange(of: typing) { if typing { placeCaret() } }
    }

    /// The caret where the model put it, once, after the field has the keyboard (taking it would select every word).
    private func placeCaret() {
        guard let at = model.caret else { selection = nil; return }
        model.caret = nil
        let words = model.typed
        selection = TextSelection(insertionPoint: String.Index(utf16Offset: min(at, words.utf16.count), in: words))
    }

    /// A point on the view as a point on the capture, through the zoom and the backdrop's preview.
    private func point(_ at: CGPoint) -> CGPoint { model.capturePoint(inRoom: at) }

    /// The backdrop's preview, drawn as MarkupRenderer.framed draws the export: its fill over the export's canvas fitted to the room (a
    /// picture fill's picture covering it), a shadow under the capture's rounded spot, then the space moved and clipped
    /// so the capture and its marks draw inside it. `top` is moved the same way but clipped to the canvas, for the
    /// backdrop's marks.
    private func frame(_ ctx: inout GraphicsContext, top: inout GraphicsContext, _ b: Backdrop) {
        let v = model.preview
        ctx.translateBy(x: v.origin.x, y: v.origin.y)
        ctx.scaleBy(x: v.k, y: v.k)
        let e = CGRect(origin: .zero, size: v.canvas), toDocument = CGSize(width: v.spot.minX - v.area.minX, height: v.spot.minY - v.area.minY)
        switch b.fill {
        case .colour(let rgb): ctx.fill(Path(e), with: .color(Color(Paint(rgb))))
        case .gradient(let colours) where colours.count > 1:
            ctx.fill(Path(e), with: .linearGradient(Gradient(colors: colours.map { Color(Paint($0)) }), startPoint: .zero, endPoint: CGPoint(x: e.maxX, y: e.maxY)))
        case .image, .capture:
            if let picture = model.backdropPicture {
                var clipped = ctx
                clipped.clip(to: Path(e))
                clipped.draw(Image(decorative: picture, scale: 1), in: MarkupRenderer.cover(CGSize(width: picture.width, height: picture.height), e))
            } else {
                ctx.fill(Path(e), with: .color(.gray.opacity(0.15)))
            }
        default:
            // See-through: a faint wash, so the canvas's edge shows.
            ctx.fill(Path(e), with: .color(.gray.opacity(0.15)))
        }
        let spot = Path(roundedRect: v.spot, cornerRadius: min(b.radius, min(v.spot.width, v.spot.height) / 2))
        if b.shadow > 0 {
            var shadow = ctx
            shadow.addFilter(.shadow(color: .black.opacity(0.55 * b.shadow), radius: (10 + 26 * b.shadow) / 2, y: 12 * b.shadow))
            shadow.fill(spot, with: .color(.white))
        }
        top = ctx
        top.clip(to: Path(e))
        top.translateBy(x: toDocument.width, y: toDocument.height)
        ctx.clip(to: spot)
        ctx.translateBy(x: toDocument.width, y: toDocument.height)
    }

    /// The marks as they look now: the one being typed with its words so far, the one being moved where it is going,
    /// and the one being drawn.
    private func shown() -> [Mark] {
        var marks = model.marks.map { mark in
            var m = mark
            if mark.id == model.typing, case .text(_, let at, let pill) = mark.kind { m.kind = .text("", at: at, pill: pill) }
            if model.picked.contains(mark.id), let d = model.draftMove { m = m.moved(by: d) }
            if let resized = model.draftResize, resized.id == mark.id { m = resized }
            return m
        }
        marks.removeAll { $0.id == model.typing }
        if let draft = model.draft { marks.append(draft) }
        return marks + model.hovering
    }

    /// The crop's shade and frame (with its thirds and handles while Crop is the tool), each picked mark's frame, the one
    /// picked mark's handles, and the marquee, in the fixed selection blue.
    private func chrome(_ ctx: inout GraphicsContext, size: CGSize) {
        let blue = Color(Paint(EditorModel.selection)), z = model.zoom * model.preview.k
        if model.tool == .crop {
            if let crop = model.cropEdit, crop.width >= 1, crop.height >= 1 { cropFrame(&ctx, crop, size: size, z: z) }
        } else if model.framed == nil, model.document.area != CGRect(origin: .zero, size: size) {
            // The part kept, the rest (the crop's outside, or the screen round the capture) shaded.
            let kept = model.document.area
            var shade = Path(CGRect(origin: .zero, size: size))
            shade.addRect(kept)
            ctx.fill(shade, with: .color(.black.opacity(0.45)), style: FillStyle(eoFill: true))
            if model.document.crop != nil { ctx.stroke(Path(kept), with: .color(.white), lineWidth: 1.5 / z) }
        }
        // The lines a drag snapped to (C3, C7), across the stage.
        let stage = model.stage.union(CGRect(origin: .zero, size: size))
        for guide in model.guides {
            let (a, b) = guide.segment(across: stage)
            ctx.stroke(Path { $0.move(to: a); $0.addLine(to: b) }, with: .color(Color(Paint(EditorModel.guide))), lineWidth: 1 / z)
        }
        if let marquee = model.marquee?.box {
            ctx.fill(Path(marquee), with: .color(blue.opacity(0.12)))
            ctx.stroke(Path(marquee), with: .color(blue), lineWidth: 1 / z)
        }
        let one = model.picked.count == 1
        for picked in model.marks where model.picked.contains(picked.id) {
            var mark = picked
            if let d = model.draftMove { mark = mark.moved(by: d) }
            if let resized = model.draftResize, resized.id == mark.id { mark = resized }
            let grips = one ? Grip.grips(of: mark) : []
            // A line's two ends are its handles; its frame would only hide what it points at.
            if !(one && grips.first?.grip == .start) {
                ctx.stroke(Path(Grip.frame(of: mark)), with: .color(blue), style: StrokeStyle(lineWidth: 1.5 / z, dash: [4 / z, 3 / z]))
            }
            for (_, at) in grips {
                let r = 4.5 / z
                let dot = Path(ellipseIn: CGRect(x: at.x - r, y: at.y - r, width: 2 * r, height: 2 * r))
                ctx.fill(dot, with: .color(.white))
                ctx.stroke(dot, with: .color(blue), lineWidth: 1.5 / z)
            }
        }
    }

    /// Crop at work: the rest shaded, the kept part's edge and thirds, and its handles as white corner brackets and edge
    /// bars, as Photos draws them.
    private func cropFrame(_ ctx: inout GraphicsContext, _ crop: CGRect, size: CGSize, z: CGFloat) {
        var shade = Path(CGRect(origin: .zero, size: size))
        shade.addRect(crop)
        ctx.fill(shade, with: .color(.black.opacity(0.5)), style: FillStyle(eoFill: true))
        var thirds = Path()
        for i in 1...2 {
            let x = crop.minX + crop.width * CGFloat(i) / 3, y = crop.minY + crop.height * CGFloat(i) / 3
            thirds.move(to: CGPoint(x: x, y: crop.minY)); thirds.addLine(to: CGPoint(x: x, y: crop.maxY))
            thirds.move(to: CGPoint(x: crop.minX, y: y)); thirds.addLine(to: CGPoint(x: crop.maxX, y: y))
        }
        ctx.stroke(thirds, with: .color(.white.opacity(0.4)), lineWidth: 1 / z)
        // Where the capture ended when it was taken, dashed, once the crop has moved off it (P77).
        if model.screen != nil, crop != model.taken {
            ctx.stroke(Path(model.taken), with: .color(Color(Paint(EditorModel.amber))), style: StrokeStyle(lineWidth: 1.5 / z, dash: [5 / z, 4 / z]))
        }
        ctx.stroke(Path(crop), with: .color(.white), lineWidth: 1.5 / z)
        let arm = min(18 / z, crop.width / 3, crop.height / 3), w = 3.5 / z, o = w / 2
        var handles = Path()
        for case .box(let x, let y) in Grip.eight {
            let p = Grip.box(x, y).point(on: crop.insetBy(dx: -o, dy: -o))
            if x != 0 && y != 0 {
                handles.move(to: CGPoint(x: p.x, y: p.y - CGFloat(y) * arm)); handles.addLine(to: p); handles.addLine(to: CGPoint(x: p.x - CGFloat(x) * arm, y: p.y))
            } else if x == 0 {
                handles.move(to: CGPoint(x: p.x - arm / 2, y: p.y)); handles.addLine(to: CGPoint(x: p.x + arm / 2, y: p.y))
            } else {
                handles.move(to: CGPoint(x: p.x, y: p.y - arm / 2)); handles.addLine(to: CGPoint(x: p.x, y: p.y + arm / 2))
            }
        }
        ctx.stroke(handles, with: .color(.white), style: StrokeStyle(lineWidth: w, lineCap: .square))
    }

    /// Read text's lines, boxed where they were read, in the selection's fixed blue over a light shade.
    private func boxes(_ ctx: inout GraphicsContext, _ lines: [ReadLine], size: CGSize) {
        let blue = Color(Paint(EditorModel.selection)), area = model.readArea
        ctx.fill(Path(area), with: .color(.black.opacity(0.06)))
        for line in lines {
            let r = CGRect(x: area.minX + line.box.minX * area.width, y: area.minY + line.box.minY * area.height,
                           width: line.box.width * area.width, height: line.box.height * area.height).insetBy(dx: -3, dy: -1)
            let box = Path(roundedRect: r, cornerRadius: 3)
            ctx.fill(box, with: .color(blue.opacity(0.12)))
            ctx.stroke(box, with: .color(blue.opacity(0.75)), lineWidth: 1 / model.zoom)
        }
    }

    /// The text being typed: a field over its mark, in the mark's size and colour.
    @ViewBuilder private var field: some View {
        if let id = model.typing, let mark = model.marks.first(where: { $0.id == id }), case .text(_, let at, let pill) = mark.kind {
            let place = model.roomPoint(at), k = model.preview.k * model.zoom
            TextField("Type, then Return", text: Binding(get: { model.typed }, set: { model.typed = $0 }), selection: $selection)
                .textFieldStyle(.plain)
                .font(Font(mark.face.font(mark.fontSize * k)))
                .foregroundStyle(pill ? .white : Color(Paint(mark.colour)))
                .padding(.horizontal, pill ? mark.fontSize * 0.6 * k : 0)
                .frame(minWidth: 140, alignment: .leading)
                .fixedSize()
                .background { if pill { Capsule().fill(Color(Paint(mark.colour))) } }
                .offset(x: place.x, y: place.y)
                .focused($typing)
                .onSubmit { model.commitText() }
        }
    }
}

/// While cropping, the kept size beside the size as taken, over the crop's top left (B's crop mock); a view of its own, so
/// a crop drag or a tool pick redraws it and never the capture.
struct CropSizeChip: View {
    @Environment(\.style) private var style
    let model: EditorModel

    var body: some View {
        if model.tool == .crop, let crop = model.cropEdit, crop.width >= 1, crop.height >= 1 {
            let at = model.roomPoint(crop.origin), s = model.scale
            Text(verbatim: "\(Int((crop.width * s).rounded())) × \(Int((crop.height * s).rounded())) · was \(model.image.width) × \(model.image.height)")
                .font(Font(EditorFooter.mono(style, 10.5))).foregroundStyle(style.color(\.text)).monospacedDigit().fixedSize()
                .padding(.horizontal, 7).chipFace(style)
                .offset(x: max(4, at.x), y: max(4, at.y - 30))
        }
    }
}

/// The colour picker's loupe in the pointer's place: a view of its own, so a pointer move redraws it and never the capture.
struct LoupeLayer: View {
    let model: EditorModel

    var body: some View {
        let _ = model.traceLoupe(.drawn)
        if let at = model.loupeAt, let rgb = model.sampled {
            ColourLoupe(pixels: model.pixels(around: at, side: ColourLoupe.side), colour: rgb)
                .position(model.roomPoint(at))
        }
    }
}

/// While the colour picker is on, once a second: the moves the window saw, the canvas's hover calls, the loupe's moves
/// and its draws, the last pointer and where the loupe sits (Sven on build 3659, "color picker gets stuck in editor": the
/// ruler followed the pointer, the loupe stuck). Moves without hovers: the canvas stopped hearing the pointer (its hiding,
/// pointerVisibility); loupe moves without draws: the loupe stopped redrawing. Diagnostics, out once the cause is known.
struct LoupeTrace {
    enum Step: Int { case move, hover, moved, drawn }
    private static let log = Logger(subsystem: "dev.banozz.pilot", category: "captures")
    private var counts = [0, 0, 0, 0]
    private var since = Date()
    /// The last move the window saw, in window points.
    var pointer: CGPoint?

    mutating func note(_ step: Step, loupe: CGPoint?) {
        let now = Date()
        if counts.allSatisfy({ $0 == 0 }) { since = now }
        counts[step.rawValue] += 1
        guard now.timeIntervalSince(since) >= 1 else { return }
        let c = counts, ms = Int(now.timeIntervalSince(since) * 1000)
        let p = pointer.map { "\(Int($0.x)),\(Int($0.y))" } ?? "none", l = loupe.map { "\(Int($0.x)),\(Int($0.y))" } ?? "none"
        Self.log.notice("loupe trace: \(c[0]) moves, \(c[1]) hovers, \(c[2]) loupe moves, \(c[3]) draws in \(ms) ms; pointer \(p, privacy: .public) in the window, loupe at \(l, privacy: .public)")
        counts = [0, 0, 0, 0]
        since = now
    }
}

/// The colour picker's loupe (Sven on build 62, macOS's colour sampler and CleanShot's as the bar): the capture's own
/// pixels round the pointer, `side` a side, magnified in a ring, the centre one framed, and its hex on a swatch under it.
struct ColourLoupe: View {
    static let side = 11
    static let cell: CGFloat = 10
    let pixels: [UInt32?]
    let colour: UInt32

    var body: some View {
        let n = Self.side, d = CGFloat(n) * Self.cell
        Canvas { ctx, _ in
            for (i, rgb) in pixels.enumerated() {
                let r = CGRect(x: CGFloat(i % n) * Self.cell, y: CGFloat(i / n) * Self.cell, width: Self.cell, height: Self.cell)
                ctx.fill(Path(r), with: .color(rgb.map { Color(Paint($0)) } ?? Color(white: 0.5, opacity: 0.25)))
            }
            var grid = Path()
            for k in 1..<n {
                let v = CGFloat(k) * Self.cell
                grid.move(to: CGPoint(x: v, y: 0)); grid.addLine(to: CGPoint(x: v, y: d))
                grid.move(to: CGPoint(x: 0, y: v)); grid.addLine(to: CGPoint(x: d, y: v))
            }
            ctx.stroke(grid, with: .color(.black.opacity(0.12)), lineWidth: 0.5)
            let centre = CGRect(x: CGFloat(n / 2) * Self.cell, y: CGFloat(n / 2) * Self.cell, width: Self.cell, height: Self.cell)
            ctx.stroke(Path(centre.insetBy(dx: -1, dy: -1)), with: .color(.black), lineWidth: 1)
            ctx.stroke(Path(centre), with: .color(.white), lineWidth: 1)
        }
        .frame(width: d, height: d)
        .clipShape(Circle())
        .overlay { Circle().strokeBorder(.white, lineWidth: 2) }
        .overlay { Circle().strokeBorder(.black.opacity(0.35), lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
        .overlay(alignment: .bottom) {
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 3).fill(Color(Paint(colour))).frame(width: 12, height: 12)
                    .overlay { RoundedRectangle(cornerRadius: 3).strokeBorder(.white.opacity(0.6), lineWidth: 1) }
                Text(ColourAnswer.hex(colour)).font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(.white).fixedSize()
            }
            .padding(.horizontal, 7).frame(height: 22)
            .background { Capsule().fill(.black.opacity(0.78)) }
            .offset(y: 30)
        }
    }
}

/// A borderless capture window that resizes from an 8 pt band inside every edge and corner, as Quick Notes does
/// (a00e6a9f): with no frame of its own it had only AppKit's hairline edge, which its top bar's drag area and its content
/// took (Sven on build 3657: "cant resize capture editor window"). The editor, the video editor and the image viewer.
@MainActor protocol EdgeBandWindow: NSWindow {
    /// The edges under the pointer, whose resize cursor it wears; nil off every edge.
    var edgeUnder: FaceEdges? { get set }
}

/// How far in from each edge a press resizes the window.
let edgeBand: CGFloat = 8
/// Each band resize, its window and size before and after: the next QA shows whether presses reach it.
private let edgeLog = Logger(subsystem: "dev.banozz.pilot", category: "windows")

extension EdgeBandWindow {
    /// The edges `point` (in the window) grabs; nil off every edge.
    func grabbedEdges(at point: CGPoint) -> FaceEdges? {
        FaceEdges.at(point, window: frame.size, margins: NSEdgeInsetsZero, band: edgeBand)
    }

    /// Moves reach it while Pilot is inactive, so an edge's cursor shows as the pointer passes; and its clear pixels take the
    /// mouse too: once its content is set. Unset, a click on a pixel the window draws nothing on goes through to the window
    /// behind before Pilot sees it (the window server's own test), and on Glass the top bar, the footer and the dock draw
    /// none, nor do the rounded corners on any Look: only the canvas's sides could ever be pulled (Sven on build 3659,
    /// "capture editor still cant resize"; the bar's popover, BarPanel).
    func armEdgeBand() {
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        if let contentView, !contentView.trackingAreas.contains(where: { $0.owner === self }) {
            contentView.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
        }
    }

    /// True when `event` was the band's and goes no further, called first in sendEvent. A press on an edge resizes the
    /// window; on an edge its cursor is set on every move, and neither the move nor a cursor update reaches the views
    /// under the band, which would set theirs straight back (as KeyPanel's band).
    func takesEdge(_ event: NSEvent) -> Bool {
        switch event.type {
        case .leftMouseDown:
            guard let edges = grabbedEdges(at: event.locationInWindow) else { return false }
            let from = frame.size
            resize(dragging: edges)
            edgeLog.notice("edge resize: \(String(describing: type(of: self)), privacy: .public) \(edges.rawValue) from \(Int(from.width))×\(Int(from.height)) to \(Int(self.frame.width))×\(Int(self.frame.height))")
            // The size it is let go at is the most it opens at from then on (EditorLayout.watchSize); a click that moved
            // nothing saves nothing.
            if frame.size != from { NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: self) }
            return true
        case .mouseMoved:
            if let edges = grabbedEdges(at: event.locationInWindow) {
                edges.cursor.set()
                edgeUnder = edges
                return true
            }
            if edgeUnder != nil { NSCursor.arrow.set() }
            edgeUnder = nil
            return false
        case .cursorUpdate:
            return edgeUnder != nil
        case .mouseExited:
            if edgeUnder != nil, !frame.contains(NSEvent.mouseLocation) {
                edgeUnder = nil
                NSCursor.arrow.set()
            }
            return false
        default:
            return false
        }
    }
}
