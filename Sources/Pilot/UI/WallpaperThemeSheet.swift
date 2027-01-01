import AppKit
import PilotCore
import SwiftUI

/// Themes › More › From wallpaper… (launcher-best T15; Sven on build 3425: "asks you the name, shows you the color palette,
/// asks if you wish to add even more wallpapers"): one sheet for a theme in a picture's colours. The picture, the colours
/// read from it, a name (the file's by default) and more pictures for the pack, whose colours stay the first picture's.
/// Create saves it as your theme carrying every picture as its wallpapers and tries it on; Apply stays Look's own press.
struct WallpaperThemeSheet: View {
    /// The first picture's palette, read before the sheet opens.
    let colours: ThemePack
    @State var pictures: [String]
    @State var name: String
    /// Saves the pack; the sheet closes once it returns.
    let create: (_ pictures: [String], _ name: String) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var creating = false
    @State private var error: String?
    /// Each picture's thumbnail, made once (the first larger), never in `body`: typing a name redraws it.
    @State private var images: [String: NSImage] = [:]

    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }
    private func colour(_ role: String) -> Color { Color(hex: Contrast.hex(colours.palette[role] ?? "#000000")) }
    private static let swatches = ["background", "lighter_background", "selection", "foreground", "accent", "red", "yellow", "green", "cyan", "blue", "magenta"]

    var body: some View {
        Form {
            Section {
                if let image = images[pictures[0]] {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fit).clipShape(.rect(cornerRadius: 8))
                }
                HStack(spacing: 0) {
                    ForEach(Self.swatches, id: \.self) { colour($0).frame(maxWidth: .infinity).frame(height: 26).help($0.replacingOccurrences(of: "_", with: " ")) }
                }
                .clipShape(.rect(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 3) {
                    Text("Text on this theme's background").foregroundStyle(colour("foreground"))
                    Text("Accent, links and the focused window").foregroundStyle(colour("accent"))
                }
                .font(.system(size: 12.5)).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(colour("background"), in: .rect(cornerRadius: 6))
                LabeledContent("Look", value: colours.dark ? "Dark, from the picture" : "Light, from the picture")
            }
            Section("Theme") {
                TextField("Name", text: $name, prompt: Text("A name for the theme"))
            }
            Section {
                ForEach(Array(pictures.enumerated()), id: \.element) { index, path in
                    HStack(spacing: 10) {
                        if let image = images[path] {
                            Image(nsImage: image).resizable().aspectRatio(contentMode: .fill).frame(width: 48, height: 30).clipShape(.rect(cornerRadius: 4))
                        }
                        Text((path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Spacer()
                        if index == 0 {
                            Text("Colours").foregroundStyle(Theme.muted)
                        } else {
                            Button("Remove") { pictures.remove(at: index) }.buttonStyle(.borderless)
                        }
                    }
                }
                Button("Add wallpapers…", action: addPictures)
            } header: { Text("Wallpapers") } footer: {
                Text("When you apply the theme, these go on your screens. The colours still come from the first picture.").foregroundStyle(Theme.muted)
            }
            if let error { Text(error).foregroundStyle(Theme.red) }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .task(id: pictures) {
            for path in pictures where images[path] == nil {
                images[path] = WallpaperScreen.thumbnail(URL(fileURLWithPath: path), size: path == pictures[0] ? 840 : 160)
            }
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(creating ? "Creating…" : "Create") { make() }
                    .disabled(creating || trimmed.isEmpty)
            }
        }
        // After the toolbar, so its buttons keep the system's look too.
        .pilotSheet()
    }

    private func addPictures() {
        let panel = NSOpenPanel(); panel.canChooseDirectories = false; panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image]
        panel.directoryURL = URL(fileURLWithPath: pictures[0]).deletingLastPathComponent()
        panel.begin { answer in
            guard answer == .OK else { return }
            pictures += panel.urls.map(\.path).filter { !pictures.contains($0) }
        }
    }

    private func make() {
        creating = true; error = nil
        Task {
            defer { creating = false }
            do { try await create(pictures, trimmed); dismiss() }
            catch { self.error = String(describing: error) }
        }
    }
}

/// What opens WallpaperThemeSheet: the picked picture and the colours read from it.
struct WallpaperSheetStart: Identifiable {
    let path: String
    let colours: ThemePack
    var id: String { path }
}
