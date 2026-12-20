import AppKit
import PilotCore
import SwiftUI
import UniformTypeIdentifiers

/// The canvas being drawn on (spec canvas T3, T4): the capture editor's model (EditorModel, on a page with no picture)
/// and its renderer, in canvas points with no edge, seen through a viewport the window pans and zooms. The tools on the
/// editor's keys (select 1, arrow 2, rectangle 3, ellipse 4, pen 5, highlighter 6, text 7, step 8) and the canvas's own
/// (hand H, diamond D, line L, eraser E; coordinator pick for Q4, overnight 2026-12-19). Space held, a two-finger scroll
/// or Hand pans; a pinch, ⌘ and a scroll, ⌘= and ⌘- zoom round the pointer; ⌘0 is 100%, ⇧1 fits every mark.
final class CanvasView: NSView, NSTextFieldDelegate {
    let model: EditorModel
    private(set) var style: CanvasStyle
    var viewport: CanvasViewport { didSet { changed(view: true) } }
    /// The style's picture, read once.
    private(set) var ground: CGImage?
    /// Told after every change the file keeps: a mark, the view, the style.
    var onChange: (() -> Void)?
    /// Told when Esc has nothing left to end: the window saves and closes.
    var onEscape: (() -> Void)?

    /// The tools on the toolbar, in its order.
    static let tools: [CanvasTool] = [.select, .hand, .rect, .diamond, .ellipse, .arrow, .line, .pen, .text, .highlighter, .step, .eraser]
    private(set) var tool: CanvasTool = .pen
    /// Space held: the hand, whatever the tool.
    private var spaceHeld = false
    private var panFrom: CGPoint?
    /// The eraser's sweep: the marks it has gone over, rubbed out as one undo step when the button comes up.
    private var erasing: Set<Int> = []
    /// The text being typed: its field over the canvas, the mark it types into, and the key monitor that ends it.
    private var field: NSTextField?
    private var fieldMark: Int?
    private var keys: Any?

    init(frame: NSRect, marks: [Mark], style: CanvasStyle, viewport: CanvasViewport?, ground: CGImage?) {
        let accent = Look.shared.chromeTokens(.hud).colors.accent.rgb
        model = EditorModel(page: marks, accent: accent, dark: style.dark, ground: style.ground)
        self.style = style
        self.viewport = viewport ?? CanvasViewport.fit(nil, in: frame.size)
        self.ground = ground
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        registerForDraggedTypes([.fileURL, .png, .tiff])
        // New marks in the ink that reads on this page (the editor's last swatch).
        pick(.pen)
    }

    // MARK: Pictures (spec canvas T5)

    /// ⌘V: a copied picture, or a copied picture file, at the middle of the view.
    @objc func paste(_ sender: Any?) {
        guard model.typing == nil else { return }
        let middle = viewport.canvas(CGPoint(x: bounds.midX, y: bounds.midY))
        if !place(NSPasteboard.general, at: middle) { NSSound.beep() }
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { pictures(sender.draggingPasteboard).isEmpty ? [] : .copy }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        place(sender.draggingPasteboard, at: viewport.canvas(convert(sender.draggingLocation, from: nil)))
    }

    /// Each picture on `board` kept in pictures/ and placed with its middle at `at`, the next ones a step down and right.
    private func place(_ board: NSPasteboard, at: CGPoint) -> Bool {
        var placed = 0
        for data in pictures(board) {
            guard let kept = try? CanvasPictures.keep(data) else { continue }
            let step = CGFloat(placed) * 24
            let box = CGRect(x: at.x - kept.size.width / 2 + step, y: at.y - kept.size.height / 2 + step, width: kept.size.width, height: kept.size.height)
            model.place(Mark(id: 0, kind: .picture(kept.name, in: box), colour: 0, size: 1))
            placed += 1
        }
        guard placed > 0 else { return false }
        pick(.select)
        changed(view: true)
        return true
    }

    /// The pictures on `board`: image files first (Finder's copy or drag), else the picture itself; at most 20.
    private func pictures(_ board: NSPasteboard) -> [Data] {
        let files = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
            .filter { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true }
        if !files.isEmpty { return files.prefix(20).compactMap { try? Data(contentsOf: $0) } }
        return [board.data(forType: .png) ?? board.data(forType: .tiff)].compactMap { $0 }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.scaleBy(x: viewport.zoom, y: viewport.zoom)
        ctx.translateBy(x: -viewport.offset.x, y: -viewport.offset.y)
        let shown = viewport.shown(bounds.size)
        CanvasRender.page(style, shown: shown, zoom: viewport.zoom, picture: ground, in: ctx)
        CanvasRender.marks(shownMarks().filter { $0.bounds.intersects(shown) || $0.bounds.isNull }, style: style, in: ctx)
        chrome(ctx)
        ctx.restoreGState()
    }

    /// The marks as they look now: the one being typed left to its field, the ones being moved or pulled where they are
    /// going, the ones the eraser has gone over faded, and the one being drawn.
    private func shownMarks() -> [Mark] {
        var marks = model.marks.compactMap { mark -> Mark? in
            guard mark.id != model.typing else { return nil }
            var m = mark
            if model.picked.contains(mark.id), let d = model.draftMove { m = m.moved(by: d) }
            if let resized = model.draftResize, resized.id == mark.id { m = resized }
            return m
        }
        if !erasing.isEmpty { marks.removeAll { erasing.contains($0.id) } }
        if let draft = model.draft { marks.append(draft) }
        if let draft = shapeDraft { marks.append(draft) }
        return marks
    }

    /// The marquee, each picked mark's frame and the one picked mark's handles, in the editor's selection blue.
    private func chrome(_ ctx: CGContext) {
        let blue = MarkupRenderer.cg(EditorModel.selection), z = viewport.zoom
        if let marquee = model.marquee?.box {
            ctx.setFillColor(MarkupRenderer.cg(EditorModel.selection, 0.12))
            ctx.fill(marquee)
            ctx.setStrokeColor(blue)
            ctx.setLineWidth(1 / z)
            ctx.stroke(marquee)
        }
        let one = model.picked.count == 1
        for picked in model.marks where model.picked.contains(picked.id) {
            var mark = picked
            if let d = model.draftMove { mark = mark.moved(by: d) }
            if let resized = model.draftResize, resized.id == mark.id { mark = resized }
            let grips = one ? Grip.grips(of: mark) : []
            if !(one && grips.first?.grip == .start) {
                ctx.setStrokeColor(blue)
                ctx.setLineWidth(1.5 / z)
                ctx.setLineDash(phase: 0, lengths: [4 / z, 3 / z])
                ctx.stroke(Grip.frame(of: mark))
                ctx.setLineDash(phase: 0, lengths: [])
            }
            for (_, at) in grips {
                let r = 4.5 / z, dot = CGRect(x: at.x - r, y: at.y - r, width: 2 * r, height: 2 * r)
                ctx.setFillColor(.white)
                ctx.fillEllipse(in: dot)
                ctx.setStrokeColor(blue)
                ctx.setLineWidth(1.5 / z)
                ctx.strokeEllipse(in: dot)
            }
        }
    }

    // MARK: Tools

    /// Picks a tool; the canvas's own tools draw through the editor's nearest one (diamond on Rectangle's colour and
    /// size, line on Arrow's), so the swatches follow.
    func pick(_ tool: CanvasTool) {
        commitText()
        self.tool = tool
        model.pick(tool.editorTool)
        updateCursor()
        needsDisplay = true
        onToolChange?()
    }
    var onToolChange: (() -> Void)?

    func setStyle(_ style: CanvasStyle, ground: CGImage?) {
        if style.dark != self.style.dark { model.reink(dark: style.dark) }
        self.style = style
        self.ground = ground
        needsDisplay = true
        changed(view: false)
    }

    private func updateCursor() {
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        let cursor: NSCursor = spaceHeld || tool == .hand ? (panFrom == nil ? .openHand : .closedHand)
            : tool == .text ? .iBeam : tool == .select ? .arrow : .crosshair
        addCursorRect(bounds, cursor: cursor)
    }

    // MARK: Pointer

    private func point(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
    private func canvasPoint(_ event: NSEvent) -> CGPoint { viewport.canvas(point(event)) }
    private func shift(_ event: NSEvent) -> Bool { event.modifierFlags.contains(.shift) }

    /// The diamond or line being drawn: the editor has no such tool, so the canvas draws its draft itself.
    private var shapeDraft: Mark?
    private var shapeFrom: CGPoint?

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if spaceHeld || tool == .hand {
            panFrom = point(event)
            updateCursor()
            return
        }
        let p = canvasPoint(event)
        switch tool {
        case .eraser:
            erasing = []
            erase(at: p)
        case .diamond, .line:
            commitText()
            model.deselect()
            shapeFrom = p
            shapeDraft = nil
        default:
            model.clicks = event.clickCount
            model.begin(p, shift: shift(event))
            syncText()
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        if let from = panFrom {
            let now = point(event)
            viewport.pan(by: CGSize(width: now.x - from.x, height: now.y - from.y))
            panFrom = now
            return
        }
        let p = canvasPoint(event)
        switch tool {
        case .eraser: erase(at: p)
        case .diamond, .line:
            guard let from = shapeFrom else { return }
            shapeDraft = shape(from: from, to: p, shift: shift(event))
        default: model.drag(p, shift: shift(event))
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if panFrom != nil {
            panFrom = nil
            updateCursor()
            return
        }
        let p = canvasPoint(event)
        switch tool {
        case .eraser:
            if !erasing.isEmpty {
                model.delete(Array(erasing))
                erasing = []
                changed(view: false)
            }
        case .diamond, .line:
            if let from = shapeFrom, let mark = shape(from: from, to: p, shift: shift(event)), EditorModel.counts(mark) {
                model.place(mark)
                changed(view: false)
            }
            shapeFrom = nil
            shapeDraft = nil
        default:
            let before = model.marks
            model.end(p, shift: shift(event))
            syncText()
            if model.marks != before { changed(view: false) }
        }
        needsDisplay = true
    }

    /// Every mark under the eraser at `p` goes on the sweep.
    private func erase(at p: CGPoint) {
        for mark in model.marks where mark.hit(p) { erasing.insert(mark.id) }
    }

    /// A diamond in the box dragged, or a line between the two points; Shift squares the diamond or keeps the line to 45°.
    private func shape(from a: CGPoint, to b: CGPoint, shift: Bool) -> Mark? {
        var b = b
        if shift {
            let dx = b.x - a.x, dy = b.y - a.y
            if tool == .diamond {
                let d = max(abs(dx), abs(dy))
                b = CGPoint(x: a.x + (dx < 0 ? -d : d), y: a.y + (dy < 0 ? -d : d))
            } else {
                let angle = (atan2(dy, dx) / (.pi / 4)).rounded() * (.pi / 4), length = hypot(dx, dy)
                b = CGPoint(x: a.x + cos(angle) * length, y: a.y + sin(angle) * length)
            }
        }
        let kind: Mark.Kind = tool == .diamond ? .diamond(EditorModel.rect(a, b), filled: model.second) : .line(from: a, to: b)
        return Mark(id: 0, kind: kind, colour: model.colour, size: model.size(of: model.tool))
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            let k = exp(-event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1))
            viewport.zoom(to: viewport.zoom * k, about: point(event))
        } else {
            let d = event.hasPreciseScrollingDeltas ? 1 : 10.0
            viewport.pan(by: CGSize(width: event.scrollingDeltaX * d, height: event.scrollingDeltaY * d))
        }
    }

    override func magnify(with event: NSEvent) {
        viewport.zoom(to: viewport.zoom * (1 + event.magnification), about: point(event))
    }

    /// Zoomed in or out a step round the middle of the window.
    func zoomStep(_ up: Bool) {
        viewport.zoom(to: viewport.zoom * (up ? 1.25 : 0.8), about: CGPoint(x: bounds.midX, y: bounds.midY))
    }

    func zoomActual() { viewport.zoom(to: 1, about: CGPoint(x: bounds.midX, y: bounds.midY)) }

    /// Every mark in view.
    func fit() { viewport = CanvasViewport.fit(CanvasFile.bounds(of: model.marks), in: bounds.size) }

    private func changed(view: Bool) {
        if view { needsDisplay = true }
        onChange?()
    }

    // MARK: Keys

    /// ⌘Z, ⇧⌘Z, ⌘A, ⌘=, ⌘-, ⌘0; while a text is typed they are the field's.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option])
        guard flags == .command, model.typing == nil, window?.firstResponder === self else { return false }
        switch (event.charactersIgnoringModifiers?.lowercased(), shift(event)) {
        case ("z", false): model.undo(); changed(view: true)
        case ("z", true): model.redo(); changed(view: true)
        case ("a", false): pick(.select); model.selectAll(); needsDisplay = true
        case ("=", _), ("+", _): zoomStep(true)
        case ("-", _): zoomStep(false)
        case ("0", false): zoomActual()
        default: return false
        }
        return true
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .option])
        guard flags.isEmpty else { return super.keyDown(with: event) }
        switch Int64(event.keyCode) {
        case KeyCode.escape: escape()
        case KeyCode.delete, KeyCode.forwardDelete:
            guard !model.picked.isEmpty else { return }
            model.deleteSelected()
            changed(view: true)
        case 36, 76:
            // Return types into the one picked text again.
            if model.picked.count == 1, let mark = model.marks.first(where: { $0.id == model.picked[0] }), case .text = mark.kind {
                model.edit(mark.id)
                syncText()
            }
        case 49:
            if !event.isARepeat { spaceHeld = true; updateCursor() }
        default:
            guard let c = event.charactersIgnoringModifiers else { return }
            if shift(event), c == "!" || c == "1" { return fit() }
            if let tool = CanvasTool.picked(by: c) { pick(tool) }
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { spaceHeld = false; updateCursor() } else { super.keyUp(with: event) }
    }

    /// Esc one layer at a time (coordinator pick for Q5, overnight 2026-12-19): the picked marks are dropped, then the
    /// window saves and closes. A text being typed is ended by the field's own key monitor first.
    func escape() {
        if !model.picked.isEmpty {
            model.deselect()
            needsDisplay = true
            return
        }
        onEscape?()
    }

    // MARK: Text

    /// The field follows the model: shown over the text being typed, in its colour and size at the zoom, gone once the
    /// typing ends. The typed words are never logged.
    func syncText() {
        guard let id = model.typing, let mark = model.marks.first(where: { $0.id == id }), case .text(_, let at, _) = mark.kind else {
            return endText()
        }
        let field = self.field ?? startText()
        var face = mark.face
        if style.sketchy, face.family == .system { face.family = .hand }
        field.font = face.font(mark.fontSize * viewport.zoom) as NSFont
        field.textColor = NSColor(Color(Paint(mark.colour)))
        if fieldMark != id {
            fieldMark = id
            field.stringValue = model.typed
            fit(field, at: viewport.window(at))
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
        // Esc and Return end the typing; Option and a tool's digit ends it and picks that tool.
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === window, model.typing != nil, let key = EditorPanel.key(event) else { return event }
            if case .char(let c, _, _, true) = key {
                guard let tool = CanvasTool.picked(by: c) else { return event }
                commitText()
                pick(tool)
                return nil
            }
            guard model.key(key) else { return event }
            syncText()
            changed(view: true)
            return nil
        }
        return field
    }

    func commitText() {
        guard model.typing != nil else { return }
        model.commitText()
        syncText()
        changed(view: true)
    }

    private func endText() {
        guard let field else { return }
        self.field = nil
        fieldMark = nil
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
        field.delegate = nil
        field.removeFromSuperview()
        needsDisplay = true
        window?.makeFirstResponder(self)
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

    func controlTextDidEndEditing(_ note: Notification) {
        guard let field, note.object as? NSTextField === field else { return }
        commitText()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { commitText(); endText() }
        super.viewWillMove(toWindow: newWindow)
    }
}

/// The canvas's tools: the editor's, and four of its own (spec canvas T5).
enum CanvasTool: String, CaseIterable {
    case select, hand, rect, diamond, ellipse, arrow, line, pen, text, highlighter, step, eraser

    /// The editor tool it draws through: its own for the editor's, the nearest for the canvas's.
    var editorTool: MarkTool {
        switch self {
        case .select, .hand, .eraser: .select
        case .rect, .diamond: .rect
        case .ellipse: .ellipse
        case .arrow, .line: .arrow
        case .pen: .pen
        case .text: .text
        case .highlighter: .highlighter
        case .step: .step
        }
    }

    var name: String {
        switch self {
        case .select: "Select"
        case .hand: "Hand"
        case .rect: "Rectangle"
        case .diamond: "Diamond"
        case .ellipse: "Ellipse"
        case .arrow: "Arrow"
        case .line: "Line"
        case .pen: "Pen"
        case .text: "Text"
        case .highlighter: "Highlighter"
        case .step: "Step"
        case .eraser: "Eraser"
        }
    }

    var symbol: String {
        switch self {
        case .hand: "hand.raised"
        case .diamond: "diamond"
        case .line: "line.diagonal"
        case .eraser: "eraser"
        default: ToolCap.symbol(editorTool)
        }
    }

    /// Its key: the editor's digit for the editor's tools, a letter for the canvas's.
    var key: String {
        switch self {
        case .hand: "H"
        case .diamond: "D"
        case .line: "L"
        case .eraser: "E"
        default: editorTool.key
        }
    }

    static func picked(by key: String) -> CanvasTool? {
        let key = key.uppercased()
        return Self.allCases.first { $0.key == key }
    }
}
