import AppKit
import OSLog
import PilotCore
import SwiftUI

/// A frozen zoom's still with its marks: the capture editor's model and renderer (EditorModel, MarkupRenderer), in the
/// panel's points from its top left. The pens on their editor keys (arrow 2, rectangle 3, ellipse 4, pen 5, highlighter 6,
/// text 7, step 8, spotlight F), the pen first, and the same on the toolbar at the bottom (ZoomToolbar; Tab hides it), with
/// the editor's swatches. Text puts a field where it is clicked, in the picked colour at the editor's size; Return or Esc
/// ends it, Option and a pen's digit ends it and picks that pen (spec zoom-box-2 T3). ⌘Z and ⇧⌘Z; ⌫ clears every mark as one undo step. ⌘C copies the picture with its marks and ⌘S saves
/// it to the captures folder (Q691: the clipboard stays), both at the display's pixels, as the room sees it; the zoom stays
/// up. Zooming out drops the marks.
final class ZoomStill: NSView, NSTextFieldDelegate {
    private let model: EditorModel
    /// The toolbar's tools, in the dock's order.
    static let tools: [MarkTool] = [.arrow, .rect, .ellipse, .pen, .highlighter, .text, .step, .spotlight]
    /// Where the mark being drawn was drawn last: a stroke redraws only round itself and where it was.
    private var drafted: CGRect = .null
    private var toolbar: NSView?
    /// The text being typed: its field over the still, the mark it types into, and the key monitor that ends it.
    private var field: NSTextField?
    private var fieldMark: Int?
    private var keys: Any?

    init(frame: NSRect, model: EditorModel) {
        self.model = model
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        let look = Look.shared
        let bar = NSHostingView(rootView: ZoomToolbar(model: model, tools: Self.tools) { [weak self] in self?.act($0) }
            .styled(.hud, look: look).pilotTheme(look: look))
        bar.sizingOptions = .intrinsicContentSize
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)
        NSLayoutConstraint.activate([bar.centerXAnchor.constraint(equalTo: centerXAnchor),
                                     bar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -24)])
        toolbar = bar
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        // The text being typed shows in its field, not under it.
        let marks = model.marks.filter { $0.id != model.typing } + (model.draft.map { [$0] } ?? [])
        Self.paint(model.image, marks: marks, scale: model.scale, size: bounds.size, in: ctx)
    }

    /// The still filling `size` with `marks` over it, in `ctx`, whose space is points from the top left (y down). The
    /// still under the marks, not only the layer under the view: the highlighter multiplies with it, as in the editor.
    nonisolated static func paint(_ image: CGImage, marks: [Mark], scale: CGFloat, size: CGSize, in ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: .zero, size: size))
        ctx.restoreGState()
        MarkupRenderer.draw(marks, in: ctx, image: image, scale: scale, size: size)
    }

    /// The picture as the room sees it: the still scaled up to `size` points at `backing` pixels each (the display's),
    /// the marks drawn sharp at that size. Off the main thread.
    nonisolated static func picture(_ image: CGImage, marks: [Mark], scale: CGFloat, size: CGSize, backing: CGFloat) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: Int((size.width * backing).rounded()), height: Int((size.height * backing).rounded()),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: backing, y: backing)
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        paint(image, marks: marks, scale: scale, size: size, in: ctx)
        return ctx.makeImage()
    }

    /// The mark being drawn redraws round itself; a spotlight (it shades the rest), a mark kept or undone, everything.
    private func redraw() {
        guard let draft = model.draft else { drafted = .null; needsDisplay = true; return }
        if case .spotlight = draft.kind { needsDisplay = true; return }
        let reach = draft.lineWidth * 5 + 8, now = draft.bounds.insetBy(dx: -reach, dy: -reach)
        setNeedsDisplay(drafted.union(now))
        drafted = now
    }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
    private func shift(_ event: NSEvent) -> Bool { event.modifierFlags.contains(.shift) }
    private func chord(_ event: NSEvent) -> NSEvent.ModifierFlags { event.modifierFlags.intersection([.command, .control, .option]) }

    override func mouseDown(with event: NSEvent) { model.begin(point(event), shift: shift(event)); redraw(); syncText() }
    override func mouseDragged(with event: NSEvent) { model.drag(point(event), shift: shift(event)); redraw() }
    override func mouseUp(with event: NSEvent) { model.end(point(event), shift: shift(event)); redraw() }

    /// ⌘Z undoes a mark, ⇧⌘Z brings it back, ⌘C copies, ⌘S saves; while a text is typed they are the field's.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard chord(event) == .command, model.typing == nil else { return false }
        // A held ⌘C or ⌘S draws and writes once.
        if event.isARepeat, ["c", "s"].contains(event.charactersIgnoringModifiers?.lowercased()) { return true }
        switch (event.charactersIgnoringModifiers?.lowercased(), shift(event)) {
        case ("z", false): act(.undo)
        case ("z", true): act(.redo)
        case ("c", false): act(.copy)
        case ("s", false): act(.save)
        default: return false
        }
        return true
    }

    /// A pen's key picks it, ⌫ clears, Tab hides or shows the toolbar; every other key goes nowhere (Esc is the panel's:
    /// it zooms out).
    override func keyDown(with event: NSEvent) {
        guard chord(event).isEmpty else { return }
        switch Int64(event.keyCode) {
        case KeyCode.delete, KeyCode.forwardDelete: act(.clear)
        case KeyCode.tab: toolbar?.isHidden.toggle()
        default:
            guard let tool = event.charactersIgnoringModifiers.flatMap(MarkTool.picked(by:)), Self.tools.contains(tool) else { return }
            act(.tool(tool))
        }
    }

    /// A key's or the toolbar's press; the still keeps the keyboard after a click on the toolbar.
    private func act(_ action: ZoomToolbar.Action) {
        switch action {
        case .tool(let tool): model.pick(tool)
        case .colour(let index): model.setColour(index); needsDisplay = true
        case .undo: model.undo(); needsDisplay = true
        case .redo: model.redo(); needsDisplay = true
        case .clear: model.clear(); needsDisplay = true
        case .copy: model.commitText(); deliver(saving: false)
        case .save: model.commitText(); deliver(saving: true)
        }
        syncText()
        if field == nil, window?.firstResponder !== self { window?.makeFirstResponder(self) }
    }

    // MARK: Text (spec zoom-box-2 T3)

    /// The field follows the model: shown over the text being typed, in its colour and size, gone once the typing ends.
    /// While it shows, the zoom's Escape is let go (ZoomBox.onZoomed nil: the tap's and, in a password field,
    /// SecureHotKeys'), so Esc and Return reach it and end the typing; it is set again when the typing ends, never once the
    /// still has left its window (the zoom went out). The typed words are never logged.
    private func syncText() {
        guard let id = model.typing, let mark = model.marks.first(where: { $0.id == id }), case .text(_, let at, _) = mark.kind else {
            return endText(restoring: true)
        }
        let field = self.field ?? startText()
        field.font = mark.face.font(mark.fontSize) as NSFont
        field.textColor = NSColor(Color(Paint(mark.colour)))
        if fieldMark != id {
            fieldMark = id
            field.stringValue = model.typed
            fit(field, at: at)
            needsDisplay = true
            window?.makeFirstResponder(field)
            if let caret = model.caret {
                field.currentEditor()?.selectedRange = NSRange(location: min(caret, field.stringValue.utf16.count), length: 0)
                model.caret = nil
            }
        }
    }

    private func startText() -> NSTextField {
        let field = NSTextField(string: "")
        field.placeholderString = "Type, then Return"
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = self
        addSubview(field)
        self.field = field
        ZoomBox.onZoomed(nil)
        // Before the panel's own Escape (KeyPanel.escape) and the field: Esc and Return end the typing, Option and a
        // pen's digit picks that pen.
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === window, model.typing != nil else { return event }
            let code = Int64(event.keyCode), flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if flags.isEmpty, code == KeyCode.escape || code == KeyCode.returnKey || code == KeyCode.keypadEnter {
                model.commitText()
                syncText()
                return nil
            }
            if flags == .option, let c = event.charactersIgnoringModifiers, Int(c) != nil, let tool = MarkTool.picked(by: c),
               Self.tools.contains(tool) {
                act(.tool(tool))
                return nil
            }
            return event
        }
        return field
    }

    /// The field goes; with `restoring`, while the still is in its window, the zoom's Escape comes back.
    private func endText(restoring: Bool) {
        guard let field else { return }
        self.field = nil
        fieldMark = nil
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
        field.delegate = nil
        field.removeFromSuperview()
        needsDisplay = true
        guard restoring, let window else { return }
        if let escape = (window as? KeyPanel)?.escape { ZoomBox.onZoomed(escape) }
        window.makeFirstResponder(self)
    }

    /// The field sized to its words, never narrower than its hint, its top left on the text's.
    private func fit(_ field: NSTextField, at: CGPoint) {
        let size = field.cell?.cellSize ?? field.fittingSize
        field.frame = CGRect(x: at.x, y: at.y, width: max(140, ceil(size.width) + 8), height: ceil(size.height))
    }

    func controlTextDidChange(_ note: Notification) {
        guard let field, note.object as? NSTextField === field, let id = fieldMark,
              let mark = model.marks.first(where: { $0.id == id }), case .text(_, let at, _) = mark.kind else { return }
        model.typed = field.stringValue
        fit(field, at: at)
    }

    /// Tab, or the field losing the keyboard some other way: the typing ends there.
    func controlTextDidEndEditing(_ note: Notification) {
        guard let field, note.object as? NSTextField === field else { return }
        model.commitText()
        syncText()
    }

    /// The zoom went out (the still leaves its window): the typing ends and nothing comes back.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { endText(restoring: false) }
        super.viewWillMove(toWindow: newWindow)
    }

    /// The picture copied (⌘C) or saved to the captures folder and noted in History as a capture (⌘S), drawn and written
    /// off the main thread, where the Hyper tap's run loop is; the answer on the toolbar. Nothing is captured: the picture
    /// is the frozen frame.
    private func deliver(saving: Bool) {
        let job = Unchecked((model.image, model.marks, model.scale, bounds.size, window?.backingScaleFactor ?? 2))
        let folder = CaptureSettingsStore.shared.folder(.capture)
        Task { @MainActor [weak self] in
            let made: (png: Data?, file: Result<URL, Error>?) = await Task.detached(priority: .userInitiated) {
                let (image, marks, scale, size, backing) = job.value
                guard let picture = ZoomStill.picture(image, marks: marks, scale: scale, size: size, backing: backing) else { return (nil, nil) }
                if saving { return (nil, PilotCapture.encodeAndWrite(picture, scale: backing, in: folder).file) }
                return (PilotCapture.png(picture, scale: backing), nil)
            }.value
            guard let self else { return }
            if saving {
                switch made.file {
                case .success(let url):
                    ZoomBox.log.notice("zoom box: saved \(url.lastPathComponent, privacy: .public)")
                    CaptureHistoryStore.shared.note(url, kind: .capture)
                    model.say("Saved to \(PilotCapture.shortPath(folder))")
                case .failure(let error):
                    ZoomBox.log.error("zoom box: not saved: \(error.localizedDescription, privacy: .public)")
                    model.say("The picture was not saved")
                case nil: model.say("The picture was not saved")
                }
            } else {
                guard let png = made.png else { return model.say("The picture was not copied") }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setData(png, forType: .png)
                model.say("Copied")
            }
        }
    }
}
