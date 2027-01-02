import PilotCore
import SwiftUI

/// Voice's Speech models: each downloaded, used and removed on its own, the one in use ringed.
struct SpeechModelsPopup: View {
    @Environment(\.ink) private var ink
    @Environment(\.style) private var style
    let models: SpeechModels

    var body: some View {
        SettingsPopup(title: AppSection.voiceModels.title, detail: "Each runs on this Mac. The one in use writes down what you say.", symbol: "cpu", size: CGSize(width: 680, height: 428)) {
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(models.offered, id: \.choice) { model in
                        let shape = RoundedRectangle(cornerRadius: ink.radius(10), style: .continuous), on = models.active === model
                        VStack(alignment: .leading, spacing: 0) { SpeechModelRow(model: model, models: models, first: true) }
                            .padding(.horizontal, 14).padding(.vertical, 8)
                            .background(ink.raised, in: shape)
                            .overlay { shape.strokeBorder(style.color(on ? \.accent : \.line), lineWidth: on ? 2 : 1) }
                    }
                }
            }
            .fadesAtEdges()
        }
    }
}

/// One speech model: its size and what sets it apart before the download, the download's progress, the one-time
/// preparing, then In use or Use, and Remove. A model that replaced another (Parakeet Ultra, 1.0.2, Q719) says while
/// dictation still uses the old one's files, and once it no longer does, offers to remove them: never on its own.
struct SpeechModelRow: View {
    @Environment(\.ink) private var ink
    let model: SpeechModel
    let models: SpeechModels
    /// The first row of its block.
    var first = false

    var body: some View {
        let choice = model.choice, old = choice.replaces.map(models.model)
        BlockRow(first: first) {
            VStack(alignment: .leading, spacing: 2) {
                Text(choice.name)
                FinePrint(text: "\(choice.size), \(choice.note)")
                if let old, models.active === old { FinePrint(text: "Until it is downloaded, dictation uses your \(old.choice.name) files.") }
            }
            .padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading)
            ModelStateControls(state: model.state, name: choice.name, size: choice.size, download: model.download, cancel: model.cancel) {
                if models.active === model { Chip(text: "in use") }
                else { Button("Use") { models.pick = choice }.buttonStyle(.pilot).accessibilityLabel("Use \(choice.name)") }
                Button("Remove") { models.remove(choice) }.buttonStyle(.pilot).accessibilityLabel("Remove \(choice.name)")
            }
        }
        ModelFailureRow(state: model.state)
        // Measured only while the row shows: a walk of the old folder.
        if let old, old.hasFiles, models.active !== old, let megabytes = SpeechModel.megabytes(old.folder) {
            BlockRow {
                FinePrint(text: "\(old.choice.name), the model \(choice.name) replaced, is still on this Mac.").frame(maxWidth: .infinity, alignment: .leading)
                Button("Remove the old v3 files (\(megabytes) MB)") { models.remove(old.choice) }.buttonStyle(.pilot)
            }
        }
    }
}

/// A downloaded model's controls, as each row ends: Download with its size, the download's progress, the one-time
/// preparing, `ready` once it is on disk, or Try again. Speech models and Read aloud's Kokoro share them.
struct ModelStateControls<Ready: View>: View {
    @Environment(\.ink) private var ink
    let state: SpeechModel.State
    let name: String
    let size: String
    let download: () -> Void
    let cancel: () -> Void
    @ViewBuilder let ready: () -> Ready

    var body: some View {
        switch state {
        case .absent: Button("Download \(size)", action: download).buttonStyle(.pilot).accessibilityLabel("Download \(name)")
        case .downloading(let fraction):
            ProgressView(value: fraction).frame(width: 120).accessibilityLabel("Downloading \(name)")
            Text("\(Int(fraction * 100)) %").font(ink.ui(12)).foregroundStyle(ink.muted).monospacedDigit()
            Button("Cancel", action: cancel).buttonStyle(.pilot)
        case .preparing:
            ProgressView().controlSize(.small)
            Text("Preparing, once").font(ink.ui(12)).foregroundStyle(ink.muted)
            Button("Cancel", action: cancel).buttonStyle(.pilot)
        case .ready: ready()
        case .failed: Button("Try again", action: download).buttonStyle(.pilot)
        }
    }
}

/// Why a model's download failed, on a row of its own under it.
struct ModelFailureRow: View {
    @Environment(\.ink) private var ink
    let state: SpeechModel.State

    var body: some View {
        if case .failed(let reason) = state { BlockRow { FinePrint(text: reason, color: ink.red).frame(maxWidth: .infinity, alignment: .leading) } }
    }
}
