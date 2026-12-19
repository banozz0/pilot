import PilotCore
import SwiftUI

/// The frozen zoom's toolbar (spec zoom-box-2 T1): the still's tools in the dock's order, each with its key, the editor's
/// swatches, then Undo, Redo, Clear, Copy and Save, on one editor pill at the bottom centre of the zoomed display. The
/// editor's parts (the dock's tool buttons, Swatches, ActionCap), never copies; the answer to a copy or a save shows over
/// it, as HUD tips sit under the zoom's panel. It never shows in a copy or a save. Every press goes back to the still
/// (`act`), which keeps the keyboard.
struct ZoomToolbar: View {
    let model: EditorModel
    let tools: [MarkTool]
    let act: (Action) -> Void

    enum Action { case tool(MarkTool), colour(Int), undo, redo, clear, copy, save }

    var body: some View {
        VStack(spacing: 8) {
            if let hint = model.hint { EditorHint(text: hint) }
            HStack(spacing: 6) {
                HStack(spacing: 0) {
                    ForEach(tools, id: \.self) { t in ToolDock.button(t, picked: model.tool == t) { act(.tool(t)) } }
                }
                EditorRule().padding(.horizontal, 4)
                Swatches(palette: model.palette, picked: model.colourIndex(of: model.tool)) { act(.colour($0)) }
                EditorRule().padding(.horizontal, 4)
                HStack(spacing: 2) {
                    cap("arrow.uturn.backward", "Undo", "⌘Z", .undo).disabled(!model.document.canUndo)
                    cap("arrow.uturn.forward", "Redo", "⇧⌘Z", .redo).disabled(!model.document.canRedo)
                    cap("trash", "Clear", "⌫", .clear).disabled(model.document.marks.isEmpty)
                    cap("doc.on.doc", "Copy", "⌘C", .copy)
                    cap("square.and.arrow.down", "Save", "⌘S", .save)
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .editorPill(radius: \.pop)
        }
    }

    private func cap(_ symbol: String, _ label: String, _ keys: String, _ action: Action) -> some View {
        Button { act(action) } label: { ActionCap(symbol: symbol, label: label) }.buttonStyle(.plain).help("\(label)  \(keys)")
    }
}
