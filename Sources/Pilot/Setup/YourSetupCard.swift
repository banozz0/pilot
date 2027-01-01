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

    /// Each kind, and what else goes with it that its name does not say.
    static let kinds: [(id: String, title: String, symbol: String)] = [
        ("settings", "Settings", "gearshape"), ("keys", "Keys", "command"), ("snippets", "Snippets, links, commands", "text.quote"), ("notes", "Notes and canvases", "note.text"),
        ("theme", "Themes and folder designs", "paintpalette"), ("widgets", "Widgets", "square.grid.2x2"), ("extensions", "Extensions and web apps", "puzzlepiece.extension"), ("bar", "Menu bar and Dock", "menubar.rectangle"),
    ]
    private static let more = [
        "snippets": "Scripts, AI commands, reminders",
        "theme": "Your own themes with their wallpapers",
    ]
    private static let never = ["Saved passwords and API keys", "What extensions saved themselves", "macOS permissions", "Screenshots, recordings, backdrop pictures", "Wallpapers outside your own themes",
                                "Screens and window spots", "What you opened and searched", "Which folder wears which design", "Clipboard history"]
    private static let back = ["Voices, file search, helpers", "Pilot's own themes, extensions and widgets, without your edits"]
    /// What was here and does not go, by pilot-setup's reason (SetupLeft).
    private static let stays: [(why: String, title: String)] = [
        ("missing", "Not there right now"), ("unread", "Could not be read"), ("oddName", "Names Pilot cannot save"), ("link", "Links to another place"), ("noOwner", "Settings of something you removed"),
        ("undeclared", "Settings their extension does not name"), ("unmarked", "Files Pilot does not know"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Save your setup").font(ink.ui(15, .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Text(look?.fields["size"]?.number.map { "One file, \(FolderListing.size(Int64($0)))" } ?? (problem == nil ? "Looking…" : "")).foregroundStyle(ink.muted)
            }
            HStack(alignment: .top, spacing: 14) {
                VStack(spacing: 0) {
                    KitBlock(title: "Goes along", symbol: "checkmark") {
                        ForEach(Self.kinds, id: \.id) { kind in
                            BlockRow(first: kind.id == "settings") {
                                Image(systemName: kind.symbol).frame(width: 18).accessibilityHidden(true)
                                if let more = Self.more[kind.id] { TitledText(title: Text(kind.title), detail: more).lineLimit(1).fixedSize().padding(.vertical, 4) } else { Text(kind.title) }
                                Spacer()
                                Text(amount(kind.id)).foregroundStyle(ink.muted).monospacedDigit()
                            }
                        }
                    }
                    if !left.isEmpty { list("Stays here", "macbook", left) }
                }
                VStack(spacing: 0) {
                    list("Never in the file", "lock", Self.never)
                    list("Comes back by itself", "arrow.down.circle", Self.back)
                }
            }
            HStack(spacing: 8) {
                Text(problem ?? "What you typed goes as you wrote it, so a password in a note, a script or a web app's address goes too. Web apps keep their account labels, paths in your texts can show your user name, and the file has this Mac's name.").foregroundStyle(problem == nil ? ink.muted : ink.red).lineLimit(3).fixedSize(horizontal: false, vertical: true)
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.pilot).keyboardShortcut(.cancelAction).disabled(busy)
                Button("Save…") { pick() }.buttonStyle(.pilotPrimary).keyboardShortcut(.defaultAction).disabled(look == nil || busy)
            }
            .font(ink.ui(12)).frame(minHeight: 34)
        }
        .padding(18).frame(width: 720)
        // A save that has begun ends here: closed half way, it could be pressed again.
        .interactiveDismissDisabled(busy)
        .task {
            guard look == nil else { return }
            do { look = try await YourSetup.press(["look"]) } catch { problem = error.localizedDescription }
        }
    }

    private func list(_ title: String, _ symbol: String, _ rows: [String]) -> some View {
        KitBlock(title: title, symbol: symbol) { ForEach(rows, id: \.self) { row in BlockRow(first: row == rows[0]) { Text(row).lineLimit(2).fixedSize(horizontal: false, vertical: true); Spacer() } } }
    }

    /// A file's own count of what stayed on the Mac it is from: it holds no names.
    static func reasons(_ left: [JSONValue]) -> String {
        var counts: [String: Int] = [:]
        for one in left { counts[one.fields["why"]?.string ?? "", default: 0] += Int(one.fields["count"]?.number ?? 0) }
        return stays.compactMap { why, title in counts[why].map { "\(title): \($0)" } }.joined(separator: ", ")
    }

    /// What stays, by reason: each with the first of its names.
    private var left: [String] {
        let all = (look?.fields["leftOut"]?.items ?? []).map(\.fields)
        func line(_ title: String, _ names: [String]) -> String? {
            names.isEmpty ? nil : "\(title): \(names.prefix(2).joined(separator: ", "))\(names.count > 2 ? " and \(names.count - 2) more" : "")"
        }
        let known = Set(Self.stays.map(\.why))
        return (Self.stays.map { why, title in line(title, all.filter { $0["why"]?.string == why }.compactMap { $0["name"]?.string }) }
            + [line("Other", all.filter { !known.contains($0["why"]?.string ?? "") }.compactMap { $0["name"]?.string })]).compactMap(\.self)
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
        busy = true
        problem = nil
        panel.begin { response in
            guard response == .OK, let url = panel.url else { busy = false; return }
            Task {
                do { try await YourSetup.save(to: url); dismiss() } catch { problem = error.localizedDescription }
                busy = false
            }
        }
    }
}
