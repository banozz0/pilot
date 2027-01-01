import AppKit
import PilotCore
import SwiftUI

/// Files › File search (N5, Sven 2026-10-09; on Defaults until C3, on Menu until 2026-10-10): Show hidden and system files,
/// which the Files view opens with, and the never-index list as one short card, its folders in a popup (Sven, 2026-12-29,
/// Q872). Text in images follows.
struct FileSearchBlock: View {
    @Environment(\.ink) private var ink
    @Bindable var settings: FileSearchSettings
    @Bindable var text: ImageTextSettings = .shared
    /// The reader's counts and its Clear; a test passes its own, so nothing of Sven's index is read or deleted.
    var counts: () -> (read: Int, waiting: Int) = { (ImageTextReader.shared.read, ImageTextReader.shared.waiting) }
    var clear: () -> Void = { ImageTextReader.shared.clear() }
    @State private var open = false

    var body: some View {
        // The spot a link or the search lands on, on Files' front.
        KitBlock(title: "File search", symbol: "doc.text.magnifyingglass") {
            BlockRow(first: true) {
                Toggle("Show hidden and system files", isOn: $settings.showHidden)
                    .toggleStyle(.pilotSwitchRow(info: "The Files view always opens with hidden and system files showing. To show them for just one search, press ⌘⇧. instead."))
            }
        }
        .id(AppSection.fileSearch)
        let count = settings.excluded.count
        FoldedCard(title: "Never search in", symbol: "folder.badge.minus", line: count == 0 ? "No folders" : count == 1 ? "1 folder" : "\(count) folders",
                   detail: "File search skips these", open: $open) {
            ForEach(settings.excluded.prefix(2), id: \.self) { Chip(text: $0) }
        } popup: { NeverSearchPopup(settings: settings) }
        ImageTextBlock(text: text, counts: counts, clear: clear)
    }
}

/// The folders file search skips, as chips, each with its × and a field that adds one; Reset brings the shipped list back.
/// The file index skips them entirely, so a change walks the home folder again at the next file search.
struct NeverSearchPopup: View {
    @Environment(\.ink) private var ink
    let settings: FileSearchSettings
    @State private var typed = ""
    @State private var problem: String?

    var body: some View {
        SettingsPopup(title: "Never search in", detail: "A name skips every folder with that name. Start with ~/ to skip one folder in your home.",
                      size: CGSize(width: 560, height: 400)) { EmptyView() } content: {
            VStack(alignment: .leading, spacing: 12) {
                field
                if let problem { Text(problem).font(ink.ui(12)).foregroundStyle(ink.yellow) }
                ScrollView {
                    Flow(spacing: 6, lineSpacing: 6) {
                        ForEach(settings.excluded, id: \.self) { entry in
                            Chip(text: entry) { withAnimation(Kit.change) { settings.remove(entry) } }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } foot: {
            if settings.excluded != FileExclusions.defaults {
                Button("Reset") { withAnimation(Kit.change) { settings.reset() } }.buttonStyle(.pilot).help("Brings Pilot's own list back.")
            }
        }
    }

    private var field: some View {
        HStack(spacing: 8) {
            TextField("", text: $typed, prompt: Text("Add a folder, e.g. Pods or ~/Movies").foregroundStyle(ink.muted))
                .frame(minHeight: 24).pilotField()
                .onSubmit(add)
                .onChange(of: typed) { problem = nil }
                .accessibilityLabel("Folder to leave out")
            Button(action: add) { Text("Add") }
                .buttonStyle(.pilot)
                .disabled(typed.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private func add() {
        guard !typed.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        problem = settings.add(typed)
        if problem == nil { typed = "" }
    }
}

/// Text in images (Homy-style Files, Sven 2026-10-12): the switch, the folders read as chips with Add…, the count read
/// and waiting, and Clear text index.
private struct ImageTextBlock: View {
    @Environment(\.ink) private var ink
    @Bindable var text: ImageTextSettings
    let counts: () -> (read: Int, waiting: Int)
    let clear: () -> Void
    @State private var problem: String?
    @State private var confirmingClear = false

    static let note = "Finds a screenshot by the words in it. Everything stays on this Mac. The first full read waits until your Mac is plugged in."
    static let foldersNote = "Pilot reads the png, jpg, heic and webp images in them, also in the folders inside. It still skips the folders on your Never search in list."

    var body: some View {
        KitBlock(title: "Text in images", symbol: "text.viewfinder", note: Self.note) {
            BlockRow(first: true) { Toggle("Find images by the words in them", isOn: $text.enabled).toggleStyle(.pilotSwitchRow(info: "When you search for files, Pilot also looks for the words inside your screenshots and pictures.")) }
            if text.enabled {
                BlockRow {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("Read in")
                            InfoMark(text: "Pilot only reads images in these folders. Press Add… to pick another one.")
                            Spacer()
                            if text.folders != ImageTextSettings.standardFolders {
                                Button("Reset") { withAnimation(Kit.change) { text.reset() } }.buttonStyle(.pilot)
                            }
                            Button("Add…", action: pickFolder).buttonStyle(.pilot)
                        }
                        Flow(spacing: 6, lineSpacing: 6) {
                            ForEach(text.folders, id: \.self) { entry in
                                Chip(text: entry) { withAnimation(Kit.change) { text.remove(entry) } }
                            }
                        }
                        if let problem { Text(problem).font(ink.ui(12)).foregroundStyle(ink.yellow) }
                        Text(Self.foldersNote).font(ink.ui(12)).foregroundStyle(ink.muted).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 6)
                }
            }
            BlockRow {
                ImageTextCount(counts: counts)
                Spacer()
                InfoMark(text: "Deletes the words Pilot has read so far, after asking you. It reads them again the next time it checks your images.")
                Button("Clear text index…") { confirmingClear = true }.buttonStyle(.pilotDestructive)
            }
        }
        .confirmationDialog("Clear the text index?", isPresented: $confirmingClear) {
            Button("Clear text index", role: .destructive, action: clear)
        } message: {
            Text("This deletes the words Pilot has read from your images. While Text in images is on, it reads them again the next time it checks them.")
        }
    }

    /// Panels begin rather than run modal, so the tap keeps going while one is open.
    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = URL(filePath: NSHomeDirectory())
        panel.prompt = "Read"
        panel.message = "Pick a folder. Files reads the words in its images."
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            problem = withAnimation(Kit.change) { text.add(url.standardizedFileURL.path) }
        }
    }
}

/// The reader's counts on their own, so a pass's progress redraws this line and not the folder chips.
struct ImageTextCount: View {
    let counts: () -> (read: Int, waiting: Int)

    var body: some View { Text(Self.text(counts())) }

    /// "412 images read, 3 waiting".
    static func text(_ counts: (read: Int, waiting: Int)) -> String {
        let read = counts.read == 1 ? "1 image read" : "\(counts.read) images read"
        return counts.waiting == 0 ? read : "\(read), \(counts.waiting) waiting"
    }
}
