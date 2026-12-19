import AppKit
import PilotCore

/// A frozen zoom's still with its marks: the capture editor's model and renderer (EditorModel, MarkupRenderer), in the
/// panel's points from its top left. The pens on their editor keys (arrow 2, rectangle 3, ellipse 4, pen 5, highlighter 6,
/// step 8, spotlight F), the pen first; Cmd+Z and Shift+Cmd+Z. Nothing is saved: zooming out drops it.
final class ZoomStill: NSView {
    private let model: EditorModel
    static let tools: Set<MarkTool> = [.arrow, .rect, .ellipse, .pen, .highlighter, .step, .spotlight]
    /// Where the mark being drawn was drawn last: a stroke redraws only round itself and where it was.
    private var drafted: CGRect = .null

    init(frame: NSRect, model: EditorModel) {
        self.model = model
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        // The still under the marks, not only the layer under the view: the highlighter multiplies with it, as in the editor.
        ctx.draw(model.image, in: bounds)
        ctx.restoreGState()
        MarkupRenderer.draw(model.marks + (model.draft.map { [$0] } ?? []), in: ctx, image: model.image, scale: model.scale, size: bounds.size)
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

    override func mouseDown(with event: NSEvent) { model.begin(point(event), shift: shift(event)); redraw() }
    override func mouseDragged(with event: NSEvent) { model.drag(point(event), shift: shift(event)); redraw() }
    override func mouseUp(with event: NSEvent) { model.end(point(event), shift: shift(event)); redraw() }

    /// Cmd+Z undoes a mark, Shift+Cmd+Z brings it back; no other shortcut is the still's.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard chord(event) == .command, event.charactersIgnoringModifiers?.lowercased() == "z" else { return false }
        if shift(event) { model.redo() } else { model.undo() }
        needsDisplay = true
        return true
    }

    /// A pen's key picks it; every other key goes nowhere (Esc is the panel's: it zooms out).
    override func keyDown(with event: NSEvent) {
        guard chord(event).isEmpty,
              let tool = event.charactersIgnoringModifiers.flatMap(MarkTool.picked(by:)), Self.tools.contains(tool) else { return }
        model.pick(tool)
    }
}
