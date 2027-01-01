import PilotCore
import SwiftUI
import UniformTypeIdentifiers

/// Pilot › Your setup: everything set up on this Mac, in one file, and the way in and back.
struct YourSetupCard: View {
    @State private var saving = false
    @State private var opening = false
    var body: some View {
        KitBlock(title: "Your setup", symbol: "macbook.and.iphone") {
            BlockRow(first: true) {
                SetupLine(symbol: "square.and.arrow.down", title: "Save to a file", detail: "Everything you set up, in one file")
                Spacer()
                Button("Save…") { saving = true }.buttonStyle(.pilot).accessibilityLabel("Save your setup to a file")
            }
            BlockRow {
                SetupLine(symbol: "folder", title: "Open a setup", detail: "From another Mac, or from before a change")
                Spacer()
                Button("Open…") { opening = true }.buttonStyle(.pilot).accessibilityLabel("Open a setup")
            }
        }
        .opensPopup($opening, place: .openSetup) { OpenSetupSheet() }
        .sheet(isPresented: $saving) { SaveSetupSheet().pilotSheet() }
    }
}

/// A row's picture, title and line.
struct SetupLine: View {
    let symbol: String, title: String, detail: String
    var body: some View {
        Image(systemName: symbol).frame(width: 18).accessibilityHidden(true)
        TitledText(title: Text(title), detail: detail).padding(.vertical, 4)
    }
}

/// What goes into the file and what never does, then where to save it.
struct SaveSetupSheet: View {
    @Environment(\.ink) private var ink
    @Environment(\.dismiss) private var dismiss
    /// pilot-setup's look at this Mac, nil until it is read.
    @State private var look: JSONValue?
    @State private var problem: String?
    @State private var busy = false

    /// A render passes its own.
    init(look: JSONValue? = nil) { _look = State(initialValue: look) }

    static let kinds: [(id: String, title: String, symbol: String)] = [
        ("settings", "Settings", "gearshape"), ("keys", "Keys", "command"), ("snippets", "Snippets, links, short names", "text.quote"), ("notes", "Notes and canvases", "note.text"),
        ("theme", "Themes and folder designs", "paintpalette"), ("widgets", "Widgets", "square.grid.2x2"), ("extensions", "Extensions", "puzzlepiece.extension"), ("bar", "Menu bar and Dock", "menubar.rectangle"),
    ]
    private static let never = ["Passwords and API keys", "What extensions saved themselves", "macOS permissions", "Screenshots, recordings, wallpapers", "Screens and window spots", "Clipboard history"]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Save your setup").font(ink.ui(15, .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text(look?.fields["size"]?.number.map { "One file, \(FolderListing.size(Int64($0)))" } ?? (problem == nil ? "Looking…" : "")).foregroundStyle(ink.muted)
            }
            HStack(alignment: .top, spacing: 14) {
                KitBlock(title: "Goes along", symbol: "checkmark") {
                    ForEach(Self.kinds, id: \.id) { kind in
                        BlockRow(first: kind.id == "settings") {
                            Image(systemName: kind.symbol).frame(width: 18).accessibilityHidden(true)
                            Text(kind.title)
                            Spacer()
                            Text(amount(kind.id)).foregroundStyle(ink.muted).monospacedDigit()
                        }
                    }
                }
                VStack(spacing: 0) {
                    list("Never in the file", "lock", Self.never)
                    list("Comes back by itself", "arrow.down.circle", ["Voices, file search, helpers"])
                }
            }
            HStack(spacing: 8) {
                Text(problem ?? "A note or snippet goes as you wrote it.").foregroundStyle(problem == nil ? ink.muted : ink.red).lineLimit(2)
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.pilot).keyboardShortcut(.cancelAction)
                Button("Save…") { pick() }.buttonStyle(.pilotPrimary).keyboardShortcut(.defaultAction).disabled(look == nil || busy)
            }
            .font(ink.ui(12)).frame(minHeight: 34)
        }
        .padding(18).frame(width: 720)
        .task {
            guard look == nil else { return }
            do { look = try await YourSetup.press(["look"]) } catch { problem = error.localizedDescription }
        }
    }

    private func list(_ title: String, _ symbol: String, _ rows: [String]) -> some View {
        KitBlock(title: title, symbol: symbol) { ForEach(rows, id: \.self) { row in BlockRow(first: row == rows[0]) { Text(row); Spacer() } } }
    }

    /// How many there are, and how much they weigh once that is worth knowing.
    private func amount(_ kind: String) -> String {
        guard let look else { return "" }
        let amount = look.fields["amounts"]?.fields[kind]?.fields ?? [:], size = amount["size"]?.number ?? 0
        guard let count = amount["count"]?.number, count > 0 else { return "None" }
        return size < 1_000_000 ? "\(Int(count))" : "\(Int(count)), \(FolderListing.size(Int64(size)))"
    }

    private func pick() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(NSFullUserName().split(separator: " ").first.map { "\($0)'s Pilot" } ?? "My Pilot").\(YourSetup.fileExtension)"
        panel.allowedContentTypes = [UTType(filenameExtension: YourSetup.fileExtension) ?? .data]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            busy = true
            Task {
                do { try await YourSetup.save(to: url); dismiss() } catch { problem = error.localizedDescription }
                busy = false
            }
        }
    }
}
