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

/// A row in the setup popups: the words take what the amount leaves and wrap there, and the row is as high as they are,
/// also where the popup offers its cards less height than they need.
struct SetupRow: View {
    @Environment(\.ink) private var ink
    var first = false, symbol = ""
    let title: String
    var detail = "", amount = ""
    var body: some View {
        BlockRow(first: first) {
            // One view: a row's layout puts a second one that does not fit on a line of its own.
            HStack(spacing: 10) {
                if !symbol.isEmpty { Image(systemName: symbol).frame(width: 18).accessibilityHidden(true) }
                TitledText(title: Text(title), detail: detail.isEmpty ? nil : detail).padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading)
                if !amount.isEmpty { Text(amount).foregroundStyle(ink.muted).monospacedDigit().fixedSize() }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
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
        ("missing", "Not there right now"), ("unread", "Could not be read"), ("oddName", "Names Pilot can't save"), ("link", "Links to a place outside Pilot's folders"), ("noOwner", "Settings of extensions and widgets you removed"),
        ("undeclared", "Settings that an extension doesn't list"), ("unmarked", "Things Pilot doesn't know"),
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
                            SetupRow(first: kind.id == "settings", symbol: kind.symbol, title: kind.title, detail: Self.more[kind.id] ?? "", amount: amount(kind.id))
                        }
                    }
                    if !left.isEmpty { list("Stays here", "macbook", left) }
                }
                VStack(spacing: 0) {
                    list("Never in the file", "lock", Self.never.map { ($0, "") })
                    list("Comes back by itself", "arrow.down.circle", Self.back.map { ($0, "") })
                }
            }
            HStack(spacing: 8) {
                Text(problem ?? "The file holds your texts as you wrote them, so a password in a note, a script or a web app's address is in it too. It also has this Mac's name and the account labels of your web apps, and paths in your texts can show your user name.").foregroundStyle(problem == nil ? ink.muted : ink.red).lineLimit(3).fixedSize(horizontal: false, vertical: true)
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

    private func list(_ title: String, _ symbol: String, _ rows: [(title: String, detail: String)]) -> some View {
        KitBlock(title: title, symbol: symbol) { ForEach(rows, id: \.title) { row in SetupRow(first: row.title == rows[0].title, title: row.title, detail: row.detail) } }
    }

    /// A file's own count of what stayed on the Mac it is from: it holds no names.
    static func reasons(_ left: [JSONValue]) -> String {
        var counts: [String: Int] = [:]
        for one in left { counts[one.fields["why"]?.string ?? "", default: 0] += SetupWords.count(one.fields["count"]) }
        return stays.compactMap { why, title in counts[why].map { "\(title): \($0)" } }.joined(separator: ", ")
    }

    private var left: [(title: String, detail: String)] { Self.staying(look?.fields["leftOut"]?.items ?? []) { id in ExtensionCatalogueModel.shared.index?.entries.first { $0.id == id }?.title } }

    /// What stays, by reason, each with the first of its names: a name as the user knows it, never a path or a setting's key.
    /// `known` is an extension's own title, where Pilot's list is read.
    static func staying(_ leftOut: [JSONValue], known titles: (String) -> String? = { _ in nil }) -> [(title: String, detail: String)] {
        let all = leftOut.map(\.fields), known = Set(stays.map(\.why))
        func row(_ title: String, _ things: [[String: JSONValue]]) -> (title: String, detail: String) {
            var names: [String] = [], settings = 0
            for thing in things {
                if thing["place"]?.string.map({ $0.hasPrefix("setting:") || $0.hasPrefix("field:") }) == true { settings += 1; continue }
                let name = thing["name"]?.string ?? "", path = name.split(separator: "/").map(String.init)
                // An extension's or a widget's own file is said by whose it is: "ai-usage" is its folder.
                let isData = path.count > 2 && ["ExtensionData", "WidgetData", "Extensions", "Widgets"].contains(path[0])
                let said = isData ? titles(path[1]) ?? path[1].replacing("-", with: " ") : path.last ?? name
                if !names.contains(said) { names.append(said) }
            }
            let more = names.count - 3
            return (title, (names.prefix(3) + (more > 0 ? ["\(more) more"] : []) + (settings > 0 ? [settings == 1 ? "1 setting" : "\(settings) settings"] : [])).joined(separator: ", "))
        }
        var groups = (stays.map { why, title in (title: title, things: all.filter { $0["why"]?.string == why }) } + [("Other", all.filter { !known.contains($0["why"]?.string ?? "") })]).filter { !$0.things.isEmpty }
        // Three rows at most, so the popup fits a small screen: the rest is one row.
        if groups.count > 3 { groups = groups.prefix(2) + [("Other", groups.dropFirst(2).flatMap(\.things))] }
        return groups.map { row($0.title, $0.things) }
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
