import AppKit
import PilotCore
import SwiftUI

/// The text being typed on a mark (spec zoom-box-2 T3; the canvas shares it, spec canvas T3): a field over the text, in
/// its colour and size, gone once the typing ends, and a key monitor ahead of it that hands Esc, Return and the editor's
/// keys to the model(). The zoom box's still and a canvas each hold one. The typed words are never logged.
@MainActor
final class MarkTextField: NSObject, NSTextFieldDelegate {
    /// What Option and a digit do while typing: the field's own, the model's (the editor's pens), or taken by the host.
    enum OptionDigit { case field, model, taken }

    private weak var host: NSView?
    /// The model typed into: ZoomStill swaps its still's for its board's.
    private let model: () -> EditorModel
    /// Where a mark's point sits in the host, and the scale its words show at (a canvas's zoom).
    var place: (CGPoint) -> CGPoint = { $0 }
    var zoom: () -> CGFloat = { 1 }
    /// The mark as the host draws it (a sketchy canvas writes by hand, in its page's ink).
    var shown: (Mark) -> Mark = { $0 }
    var optionDigit: (String) -> OptionDigit = { _ in .model }
    /// Told as the field comes, as it goes (`restoring` while the host stays in its window), and after the model changed.
    var onStart: () -> Void = {}
    var onEnd: (_ restoring: Bool) -> Void = { _ in }
    var onChange: () -> Void = {}
    private(set) var field: NSTextField?
    private var fieldMark: Int?
    private var keys: Any?

    init(host: NSView, model: @escaping () -> EditorModel) {
        self.host = host
        self.model = model
    }

    /// The field follows the model: shown over the text being typed, gone once the typing ends.
    func sync() {
        guard let id = model().typing, let typed = model().marks.first(where: { $0.id == id }), case .text(_, let at, _) = typed.kind else {
            return end(restoring: true)
        }
        let field = self.field ?? start()
        let mark = shown(typed)
        field.font = mark.face.font(mark.fontSize * zoom()) as NSFont
        field.textColor = NSColor(Color(Paint(mark.colour)))
        guard fieldMark != id else { return }
        fieldMark = id
        field.stringValue = model().typed
        fit(field, at: place(at))
        host?.needsDisplay = true
        host?.window?.makeFirstResponder(field)
        if let caret = model().caret {
            field.currentEditor()?.selectedRange = NSRange(location: min(caret, field.stringValue.utf16.count), length: 0)
            model().caret = nil
        }
    }

    private func start() -> NSTextField {
        let field = NSTextField(string: "")
        field.placeholderString = "Type, then Return"
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.delegate = self
        host?.addSubview(field)
        self.field = field
        onStart()
        // Ahead of the field and the window's own keys: Esc and Return end the typing; Option and a digit as the host says.
        keys = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === host?.window, model().typing != nil, let key = EditorPanel.key(event) else { return event }
            if case .char(let c, _, _, true) = key {
                switch optionDigit(c) {
                case .field: return event
                case .taken: return nil
                case .model: break
                }
            }
            guard model().key(key) else { return event }
            sync()
            onChange()
            return nil
        }
        return field
    }

    /// The field goes; with `restoring`, the host takes the keyboard back.
    func end(restoring: Bool) {
        guard let field else { return }
        self.field = nil
        fieldMark = nil
        if let keys { NSEvent.removeMonitor(keys) }
        keys = nil
        field.delegate = nil
        field.removeFromSuperview()
        host?.needsDisplay = true
        onEnd(restoring)
        guard restoring, let host, let window = host.window else { return }
        window.makeFirstResponder(host)
    }

    /// The field sized to its words, never narrower than its hint, its top left on the text's.
    private func fit(_ field: NSTextField, at: CGPoint) {
        let size = field.cell?.cellSize ?? field.fittingSize
        field.frame = CGRect(x: at.x, y: at.y, width: max(140, ceil(size.width) + 8), height: ceil(size.height))
    }

    func controlTextDidChange(_ note: Notification) {
        guard let field, note.object as? NSTextField === field else { return }
        model().typed = field.stringValue
        fit(field, at: field.frame.origin)
    }

    /// Tab, or the field losing the keyboard some other way: the typing ends there.
    func controlTextDidEndEditing(_ note: Notification) {
        guard let field, note.object as? NSTextField === field else { return }
        model().commitText()
        sync()
        onChange()
    }
}
