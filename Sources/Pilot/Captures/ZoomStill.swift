import AppKit
import OSLog
import PilotCore
import SwiftUI

/// A frozen zoom's still with its marks: the capture editor's model and renderer (EditorModel, MarkupRenderer), in the
/// panel's points from its top left. The tools on their editor keys (select 1, arrow 2, rectangle 3, ellipse 4, pen 5,
/// highlighter 6, text 7, step 8, spotlight F), the pen first, and the same on the toolbar at the bottom (ZoomToolbar; Tab
/// hides it), with the editor's swatches. Select picks a mark to move, resize by its handles, recolour or delete (⌫),
/// as in the editor; Esc lets the pick go before it zooms out (spec zoom-box-2 T8). Text puts a field where it is clicked, in the picked colour at the editor's size;
/// Return or Esc ends it, Option and a pen's digit ends it and picks that pen (spec zoom-box-2 T3). ⌘Z and ⇧⌘Z; ⌫
/// clears every mark as one undo step when nothing is picked. ⌘C copies the picture with its marks and ⌘S saves it to the captures folder
/// (Q691: the clipboard stays), both at the display's pixels, as the room sees it; the zoom stays up. Zooming out drops
/// the marks.
final class ZoomStill: NSView, NSTextFieldDelegate {
    /// The frozen picture's page, and the whiteboard's once W or K opened it: a page of its own, its own marks and undo.
    private let still: EditorModel
    /// Made at the first W or K, on the still's tool, from the theme the still's model was made from.
    private lazy var board: EditorModel = {
        let tokens = Look.shared.chromeTokens(.hud)
        let page = EditorModel(image: still.image, scale: still.scale, accent: still.accent, dark: tokens.dark, ground: still.ground)
        page.pick(still.tool)
        return page
    }()
    /// The board's colour while it shows; nil shows the still.
    private var boardColour: UInt32?
    /// The page showing.
    private var model: EditorModel { boardColour == nil ? still : board }
    /// The toolbar's tools, in the dock's order.
    static let tools: [MarkTool] = [.select, .arrow, .rect, .ellipse, .pen, .highlighter, .text, .step, .spotlight]
    /// Where the mark being drawn, or Select's pick being dragged, was drawn last: a drag redraws only round it and where
    /// it was.
    private var drafted: CGRect = .null
    /// Select's pick, shown: a just-drawn mark stays picked under its pen (EditorModel.end), unseen and untouched by ⌫.
    private var hasPick: Bool { model.tool == .select && !model.picked.isEmpty }
    private static let blue = NSColor(Color(Paint(EditorModel.selection))).cgColor
    private var toolbar: NSHostingView<AnyView>?
    /// The text being typed: its field over the still, the mark it types into, and the key monitor that ends it.
    private var field: NSTextField?
    private var fieldMark: Int?
    private var keys: Any?

    init(frame: NSRect, model: EditorModel) {
        still = model
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        let bar = NSHostingView(rootView: bar(for: model))
        bar.sizingOptions = .intrinsicContentSize
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)
        NSLayoutConstraint.activate([bar.centerXAnchor.constraint(equalTo: centerXAnchor),
                                     bar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -24)])
        toolbar = bar
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// The toolbar on `page`'s model.
    private func bar(for page: EditorModel) -> AnyView {
        let look = Look.shared
        return AnyView(ZoomToolbar(model: page, tools: Self.tools) { [weak self] in self?.act($0) }.styled(.hud, look: look).pilotTheme(look: look))
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        // The text being typed shows in its field, not under it; a picked mark where a drag is taking it.
        let marks = model.marks.compactMap { $0.id == model.typing ? nil : placed($0) } + (model.draft.map { [$0] } ?? [])
        Self.paint(model.image, marks: marks, scale: model.scale, size: bounds.size, ground: boardColour, in: ctx)
        if model.tool == .select { selection(ctx, marks: marks) }
    }

    /// A mark where a Select drag is taking it.
    private func placed(_ mark: Mark) -> Mark {
        if let resized = model.draftResize, resized.id == mark.id { return resized }
        if let d = model.draftMove, model.picked.contains(mark.id) { return mark.moved(by: d) }
        return mark
    }

    /// Select's marquee, each picked mark's frame and the one picked mark's handles, as the editor draws them (its
    /// selection blue); only on the screen, never in a copy or save.
    private func selection(_ ctx: CGContext, marks: [Mark]) {
        let blue = Self.blue
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setStrokeColor(blue)
        if let marquee = model.marquee?.box {
            ctx.setFillColor(blue.copy(alpha: 0.12) ?? blue)
            ctx.fill(marquee)
            ctx.setLineWidth(1)
            ctx.stroke(marquee)
        }
        let picked = marks.filter { model.picked.contains($0.id) }
        for mark in picked {
            let grips = picked.count == 1 ? Grip.grips(of: mark) : []
            // A line's two ends are its handles; its frame would only hide what it points at.
            if grips.first?.grip != .start {
                ctx.setLineWidth(1.5)
                ctx.setLineDash(phase: 0, lengths: [4, 3])
                ctx.stroke(Grip.frame(of: mark))
                ctx.setLineDash(phase: 0, lengths: [])
            }
            for (_, at) in grips {
                let dot = CGRect(x: at.x - 4.5, y: at.y - 4.5, width: 9, height: 9)
                ctx.setFillColor(.white)
                ctx.fillEllipse(in: dot)
                ctx.setLineWidth(1.5)
                ctx.strokeEllipse(in: dot)
            }
        }
    }

    /// Esc on the frozen zoom: true when the still used it (Select's pick goes, the zoom stays); ZoomBox's Escape asks
    /// first. While a text is typed the zoom's Escape is let go, so it never comes here.
    func escape() -> Bool {
        guard hasPick else { return false }
        model.deselect()
        redraw()
        return true
    }

    /// The still filling `size` with `marks` over it, in `ctx`, whose space is points from the top left (y down); a board's
    /// `ground` colour in its place. The still under the marks, not only the layer under the view: the highlighter
    /// multiplies with it, as in the editor.
    nonisolated static func paint(_ image: CGImage, marks: [Mark], scale: CGFloat, size: CGSize, ground: UInt32?, in ctx: CGContext) {
        if let ground {
            ctx.setFillColor(NSColor(Color(Paint(ground))).cgColor)
            ctx.fill(CGRect(origin: .zero, size: size))
        } else {
            ctx.saveGState()
            ctx.translateBy(x: 0, y: size.height)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(image, in: CGRect(origin: .zero, size: size))
            ctx.restoreGState()
        }
        MarkupRenderer.draw(marks, in: ctx, image: image, scale: scale, size: size)
    }

    /// The picture as the room sees it: the still scaled up to `size` points at `backing` pixels each (the display's),
    /// the marks drawn sharp at that size. Off the main thread.
    nonisolated static func picture(_ image: CGImage, marks: [Mark], scale: CGFloat, size: CGSize, ground: UInt32?, backing: CGFloat) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: Int((size.width * backing).rounded()), height: Int((size.height * backing).rounded()),
                                  bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: backing, y: backing)
        ctx.translateBy(x: 0, y: size.height)
        ctx.scaleBy(x: 1, y: -1)
        paint(image, marks: marks, scale: scale, size: size, ground: ground, in: ctx)
        return ctx.makeImage()
    }

    /// The mark being drawn redraws round itself; a spotlight (it shades the rest), a mark kept, undone, picked or moved,
    /// everything.
    private func redraw() {
        guard let draft = model.draft else { return redrawPick() }
        if case .spotlight = draft.kind { needsDisplay = true; return }
        let reach = draft.lineWidth * 5 + 8, now = draft.bounds.insetBy(dx: -reach, dy: -reach)
        setNeedsDisplay(drafted.union(now))
        drafted = now
    }

    /// A Select drag redraws round the picked marks' frames, their handles and the marquee, now and where they were (each
    /// redraw notes where they are, so a drag's first move clears where it started); a spotlight picked (it shades the
    /// rest), another tool, or no drag, everything.
    private func redrawPick() {
        let picked = model.marks.filter { model.picked.contains($0.id) }.map(placed)
        let spotlit = picked.contains { if case .spotlight = $0.kind { true } else { false } }
        let now = model.tool != .select || spotlit ? CGRect.null : picked.reduce(model.marquee?.box ?? .null) { area, mark in
            let reach = mark.lineWidth * 5 + 8
            return area.union(Grip.frame(of: mark).insetBy(dx: -reach, dy: -reach))
        }.insetBy(dx: -2, dy: -2)
        if !now.isNull, model.draftMove != nil || model.draftResize != nil || model.marquee != nil {
            setNeedsDisplay(drafted.union(now))
        } else {
            needsDisplay = true
        }
        drafted = now
    }

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
    private func shift(_ event: NSEvent) -> Bool { event.modifierFlags.contains(.shift) }
    private func chord(_ event: NSEvent) -> NSEvent.ModifierFlags { event.modifierFlags.intersection([.command, .control, .option]) }

    private func option(_ event: NSEvent) -> Bool { event.modifierFlags.contains(.option) }

    /// A double-click with Select types into a text again, as in the editor.
    override func mouseDown(with event: NSEvent) {
        model.clicks = event.clickCount
        model.begin(point(event), shift: shift(event))
        redraw()
        syncText()
    }
    override func mouseDragged(with event: NSEvent) { model.drag(point(event), shift: shift(event), option: option(event)); redraw() }
    override func mouseUp(with event: NSEvent) { model.end(point(event), shift: shift(event), option: option(event)); redraw() }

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

    /// A tool's key picks it, ⌫ deletes Select's pick or else clears, Tab hides or shows the toolbar, W and K show the
    /// white or black board; every other key goes nowhere (Esc is the panel's: it lets the pick go, then zooms out).
    override func keyDown(with event: NSEvent) {
        guard chord(event).isEmpty else { return }
        switch Int64(event.keyCode) {
        case KeyCode.delete, KeyCode.forwardDelete:
            if hasPick { model.deleteSelected(); redraw() } else { act(.clear) }
        case KeyCode.tab: toolbar?.isHidden.toggle()
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "w": return showBoard(0xFFFFFF)
            case "k": return showBoard(0x000000)
            default: break
            }
            guard let tool = event.charactersIgnoringModifiers.flatMap(MarkTool.picked(by:)), Self.tools.contains(tool) else { return }
            act(.tool(tool))
        }
    }

    /// A key's or the toolbar's press; the still keeps the keyboard after a click on the toolbar.
    private func act(_ action: ZoomToolbar.Action) {
        switch action {
        case .tool(let tool): model.pick(tool); redraw()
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

    // MARK: Whiteboard (spec zoom-box-2 T4, Q690)

    /// W or K on the frozen zoom: the board in that colour covers the display, its own page with its own marks and undo,
    /// the same toolbar and keys; the letter of the board showing goes back to the still and its marks, the other switches
    /// the board's colour, its marks kept. It takes no picture. The page fades in the zoom's time; Reduce Motion and Low
    /// Power Mode jump. It lives in this view, so a text being typed or the zoom's fail-safes are as on the still.
    private func showBoard(_ colour: UInt32) {
        model.commitText()
        boardColour = boardColour == colour ? nil : colour
        toolbar?.rootView = bar(for: model)
        syncText()
        if !ZoomBox.jumps {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = ZoomBox.duration
            layer?.add(fade, forKey: "page")
        }
        needsDisplay = true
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
            guard let self, event.window === window, model.typing != nil, let key = EditorPanel.key(event) else { return event }
            // The editor's keys while typing (EditorModel.key), Option and a digit only for a pen the toolbar has.
            if case .char(let c, _, _, true) = key, !(MarkTool.picked(by: c).map(Self.tools.contains) ?? false) { return event }
            guard model.key(key) else { return event }
            syncText()
            return nil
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
        guard let field, note.object as? NSTextField === field else { return }
        model.typed = field.stringValue
        fit(field, at: field.frame.origin)
    }

    /// Tab, or the field losing the keyboard some other way: the typing ends there.
    func controlTextDidEndEditing(_ note: Notification) {
        guard let field, note.object as? NSTextField === field else { return }
        model.commitText()
        syncText()
    }

    /// The zoom went out (ZoomBox.zoomOut removes the still, after letting its Escape go): the typing ends before AppKit
    /// takes the keyboard from the field, so its end can never set the Escape again on a zoom that is gone.
    override func removeFromSuperview() {
        endText(restoring: false)
        super.removeFromSuperview()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { endText(restoring: false) }
        super.viewWillMove(toWindow: newWindow)
    }

    /// The picture copied (⌘C) or saved to the captures folder and noted in History as a capture (⌘S), drawn and written
    /// off the main thread, where the Hyper tap's run loop is; the answer on the toolbar. Nothing is captured: the picture
    /// is the frozen frame.
    private func deliver(saving: Bool) {
        let model = model, job = Unchecked((model.image, model.marks, model.scale, bounds.size, boardColour, window?.backingScaleFactor ?? 2))
        let folder = CaptureSettingsStore.shared.folder(.capture)
        Task { @MainActor [weak self] in
            let made: (png: Data?, file: Result<URL, Error>?) = await Task.detached(priority: .userInitiated) {
                let (image, marks, scale, size, ground, backing) = job.value
                guard let picture = ZoomStill.picture(image, marks: marks, scale: scale, size: size, ground: ground, backing: backing) else { return (nil, nil) }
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
