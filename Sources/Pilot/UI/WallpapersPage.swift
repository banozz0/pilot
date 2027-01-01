import AppKit
import ImageIO
import PilotCore
import SwiftUI

/// Desktop › Wallpapers (story 160; one page since Sven, 2026-12-29, Q869: "I basically only see 2 options, use my folder
/// ... or use the wallpapers from the theme"): each screen's wallpaper now with Previous and Next (a click on it opens Browse
/// all for that screen, and a picture dropped on its card goes there, Sven 2027-01-01), where the pictures come
/// from, The theme's or My folder, then Shuffle, Change every and the Next wallpaper key. A screen's or workspace's own
/// folders and which screens the key changes have no row: `pilot set wallpaper.ownFolders`, `wallpaper.scope`.
struct WallpapersPage: View {
    @Environment(\.ink) private var ink
    @Bindable var settings: WallpaperSettings
    let look: Look
    let nicknames: DisplayNicknames
    /// Each screen and its wallpaper now, and both picks' pictures; a render passes its own and nothing is read.
    @State private var screens: [WallpaperScreen]
    @State private var picks: Picks
    private let reads: Bool
    /// Counts the wallpaper changes heard of, each a new read of the screens.
    @State private var changes = 0
    /// Why the theme in use could not take My folder, or its own wallpapers back.
    @State private var problem: String?
    /// The theme's picked with no theme applied: nothing changes yet, so it says when.
    @State private var waits = false
    /// A pick on its way: the list follows once the theme is applied.
    @State private var taking = false

    /// The two tiles' small pictures, and how many images My folder holds.
    struct Picks { var theme: NSImage?, mine: NSImage?, count = 0 }

    init(settings: WallpaperSettings = .shared, look: Look = .shared, screens: [WallpaperScreen]? = nil, picks: Picks = Picks(),
         nicknames: DisplayNicknames = .shared) {
        (self.settings, self.look, self.nicknames) = (settings, look, nicknames)
        _screens = State(initialValue: screens ?? [])
        _picks = State(initialValue: picks)
        reads = screens == nil
    }

    var body: some View {
        let shown = self.shown
        KitPage {
            // One or two screens as halves of the row, over the two picks; more wrap.
            LazyVGrid(columns: shown.count < 3 ? Array(repeating: GridItem(.flexible(), spacing: gap), count: 2) : [GridItem(.adaptive(minimum: 240), spacing: gap)],
                      spacing: gap) {
                ForEach(shown) { screenCard($0, among: shown) }
            }
            .padding(.top, gap)
            HStack(spacing: gap) {
                pick("The theme's", detail: "Changes with each theme", picture: picks.theme, picked: !mine) { choose(mine: false) }
                pick("My folder", detail: folderLine, picture: picks.mine, picked: mine) { choose(mine: true) } trailing: {
                    Button(settings.themeFolders.isEmpty ? "Choose…" : "Change…") { chooseFolders() }.buttonStyle(.pilot)
                }
                .help(settings.themeFolders.joined(separator: "\n"))
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, gap)
            if let problem { FinePrint(text: problem, color: ink.red).padding(.top, 8) }
            else if waits { FinePrint(text: "Your wallpaper changes with the next theme you apply.").padding(.top, 8) }
            else if let others { FinePrint(text: others).padding(.top, 8) }
            InstrumentBlock { cycleRows }.padding(.top, gap)
        }
        .pageBar { Button("Browse all…") { GalleryWindow.shared.openWallpapers() }.buttonStyle(.pilot) }
        .task(id: Reading(urls: settings.urls, ownFolders: settings.ownFolders, own: settings.screenSources,
                          workspaceOwn: settings.workspaceSources, fit: settings.fitShape, order: settings.order, seed: settings.seed,
                          changes: changes)) {
            if reads { await readScreens() }
        }
        .task(id: PickReading(mine: settings.themeFolders, theme: look.themeID, order: settings.order, seed: settings.seed)) {
            if reads { await readPicks() }
        }
        .onReceive(NotificationCenter.default.publisher(for: WallpaperSwitch.changed)) { _ in changes += 1 }
    }

    private var gap: CGFloat { ink.style.density.padding }
    /// My folder is the pick: no folder yet reads as The theme's.
    private var mine: Bool { settings.themeOverride != nil }

    /// The pick is lit, but Next uses another list: one a person added before My folder was a pick, or Restore gave back.
    private var idle: Bool { mine && settings.sources != settings.themeFolders }
    /// Said while folders from before still cycle, which no row shows.
    private var others: String? {
        if taking { return nil }
        if idle { return "Next isn't using My folder yet. Press it to switch." }
        let own = switch settings.ownFolders {
        case .nothing: false
        case .eachScreen: !settings.screenSources.isEmpty
        case .eachWorkspace: !settings.workspaceSources.isEmpty
        }
        if own { return "A screen or workspace with its own folder keeps using it." }
        return !mine && settings.hasOwnSources ? "Next also uses folders you added before." : nil
    }

    @ViewBuilder private var cycleRows: some View {
        BlockRow(first: true) {
            Toggle("Shuffle", isOn: Binding(get: { settings.order == .shuffle }, set: { settings.order = $0 ? .shuffle : .name }))
                .toggleStyle(.pilotSwitchRow)
        }
        .help("Pictures come in a mixed order that stays put, so Previous still goes back.")
        BlockRow {
            Text("Change every").frame(maxWidth: .infinity, alignment: .leading)
            Picker("Change every", selection: $settings.interval) {
                ForEach(WallpaperCycle.intervals, id: \.self) { Text(WallpaperCycle.intervalName($0)).tag($0) }
            }
            .labelsHidden().fixedSize()
        }
        .help("Every screen moves to its next picture on its own. It waits while the screen is locked or asleep.")
        BlockRow {
            Text("Next wallpaper").frame(maxWidth: .infinity, alignment: .leading)
            BindKey(action: "system.nextWallpaper")
        }
    }

    // MARK: Screens

    /// The screens as read, or by name alone in the first frame, so no card comes in late.
    private var shown: [WallpaperScreen] {
        guard screens.isEmpty, reads else { return screens }
        return WallpaperScreen.named()
    }

    private func screenCard(_ screen: WallpaperScreen, among shown: [WallpaperScreen]) -> some View {
        let label = screen.label(among: shown, nicknames: nicknames)
        return VStack(alignment: .leading, spacing: 10) {
            Button { GalleryWindow.shared.openWallpapers(screen: screen.id) } label: {
                WallpaperPicture(image: screen.thumb, whole: screen.portrait).frame(maxWidth: .infinity).frame(height: 168).contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityLabel("Choose a wallpaper for \(label)").help("Choose a picture for this screen")
            HStack(spacing: 8) {
                TitledText(title: label, detail: screen.detail).lineLimit(1).truncationMode(.middle).help(screen.detail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button { step(screen, forward: false) } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.pilot).accessibilityLabel("Previous wallpaper on \(label)").help("Previous wallpaper")
                Button { step(screen, forward: true) } label: { Text("Next") }
                    .buttonStyle(.pilot).accessibilityLabel("Next wallpaper on \(label)")
            }
        }
        .padding(12).blockSurface()
        .takesPicture(radius: ink.style.radii.card) { WallpaperSwitch.set($0, on: [screen.id]) }
    }

    // MARK: The theme's or My folder

    private func pick(_ title: String, detail: String, picture image: NSImage?, picked: Bool, choose: @escaping () -> Void,
                      @ViewBuilder trailing: () -> some View = { EmptyView() }) -> some View {
        HStack(spacing: 12) {
            Button(action: choose) {
                HStack(spacing: 12) {
                    WallpaperPicture(image: image).frame(width: 84, height: 52)
                    TitledText(title: title, detail: detail).frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain).accessibilityLabel("\(title), \(detail)").accessibilityAddTraits(picked ? .isSelected : [])
            trailing()
        }
        .padding(12).frame(maxHeight: .infinity).blockSurface()
        .focusBorder(on: picked, radius: ink.style.radii.card)
    }

    /// "Favourite wallpapers · 45 images", or how many folders when there are several.
    private var folderLine: String {
        let paths = settings.themeFolders
        guard let first = paths.first else { return "Your own pictures" }
        let name = paths.count == 1 ? URL(filePath: first).lastPathComponent : "\(paths.count) folders"
        return picks.count == 0 ? name : "\(name) · \(picks.count) \(picks.count == 1 ? "image" : "images")"
    }

    private func choose(mine: Bool) {
        if mine, settings.themeFolders.isEmpty { return chooseFolders() }
        guard mine != self.mine || idle else { return }
        take(on: mine)
    }

    private func chooseFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = true; panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image, .folder]
        panel.directoryURL = settings.themeFolders.first.map { URL(filePath: $0) } ?? WallpaperCycle.standardFolder.deletingLastPathComponent()
        panel.prompt = "Use"
        panel.message = "Pick a folder of wallpapers. You can pick several, or single images."
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        take(panel.urls.map(\.standardizedFileURL.path), on: true)
    }

    /// Saves the pick, then shows it, each screen on the picture it had from it: the theme in use is applied again, as its
    /// card's press does; with none applied My folder's come back, and The theme's waits for the next theme. `picked` only from the open panel: a folder kept
    /// from before may be gone (a drive unplugged), which must not stop a switch to The theme's. One that fails puts the
    /// pick back, so the tile tells the truth and a press tries again.
    private func take(_ picked: [String]? = nil, on: Bool) {
        let before = (settings.themeFolders, settings.themeFolderOn)
        (problem, waits, taking) = (nil, false, true)
        if let picked { settings.themeFolders = picked }
        settings.themeFolderOn = on
        Task {
            defer { taking = false }
            do {
                if PilotFolder.readOnly {
                    // Saved in the main app before it applies: this window's settings reach it a moment later (SettingsForwarder).
                    if let picked { _ = try await MainApp.press("set", ["wallpaper.themeFolder", SettingsSchema.joined(picked)]) }
                    _ = try await MainApp.press("set", ["wallpaper.themeFolderOn", String(on)])
                } else { ThemeCoordinator.adoptMyFolders() }
                let owner = try ThemeCoordinator.production()
                if try owner.appliedTheme().id != nil {
                    _ = try await owner.pressApplied()
                } else if on {
                    WallpaperSwitch.settle()
                } else { waits = true }
                NotificationCenter.default.post(name: WallpaperSwitch.changed, object: nil)
            } catch where ThemeCoordinator.isPassedOver(error) {
            } catch {
                problem = String(describing: error)
                (settings.themeFolders, settings.themeFolderOn) = before
            }
        }
    }

    // MARK: Reading

    private func step(_ screen: WallpaperScreen, forward: Bool) {
        // The settings process can't write the theme's ledger a step goes through ("This runs in Pilot itself"), so
        // Pilot steps the screen; its wallpaper event reads the cards again (wallpaper-paths).
        if PilotFolder.readOnly {
            Task { _ = try? await MainApp.press("wallpaper", [forward ? "next" : "previous", "--screen", String(screen.id)]) }
            return
        }
        guard let target = NSScreen.screens.first(where: { WallpaperScreen.number($0) == screen.id }) else { return }
        WallpaperSwitch.step(forward: forward, screens: [target], settings: settings)
    }

    private struct Reading: Equatable {
        let urls: [URL]
        let ownFolders: WallpaperCycle.OwnFolders
        let own: [String: [String]]
        let workspaceOwn: [String: [String]]
        let fit: Bool
        let order: WallpaperCycle.Order
        let seed: UInt64
        let changes: Int
    }

    private struct PickReading: Equatable {
        let mine: [String]
        let theme: String
        let order: WallpaperCycle.Order
        let seed: UInt64
    }

    /// Lists each set of folders once, then each screen's wallpaper, its place and a picture of it, off the main thread. The
    /// wallpaper is the one a step just set, not macOS's read, which trails it.
    private func readScreens() async {
        // One press changes several of the things read, one after the other: only the last one reads.
        if !screens.isEmpty {
            try? await Task.sleep(for: .milliseconds(50))
            guard !Task.isCancelled else { return }
        }
        let order = settings.order, seed = settings.seed, fit = settings.fitShape, kept = screens
        let now = NSScreen.screens.map { screen in
            let display = DisplayIdentity.uuid(of: screen)
            return (id: WallpaperScreen.number(screen) ?? 0, name: screen.localizedName, shape: WallpaperSwitch.shape(of: screen),
                    current: WallpaperSwitch.current(on: screen), displayUUID: display, urls: settings.urls(for: display))
        }
        let work = Task.detached { () -> [WallpaperScreen]? in
            let lists = WallpaperSettings.imageLists(now.map(\.urls), order: order, seed: seed)
            let shape = WallpaperSwitch.shapes.shape
            var rows: [WallpaperScreen] = []
            for screen in now {
                guard !Task.isCancelled else { return nil }
                let place = WallpaperCycle.place(of: screen.current, in: lists[screen.urls] ?? [], shape: shape, screen: screen.shape, fit: fit)
                let portrait = screen.shape == .portrait
                // The picture it shows already stays; an upright one shows whole, so it needs no more than its height.
                let same = kept.first { $0.id == screen.id && $0.file == screen.current && $0.portrait == portrait }?.thumb
                rows.append(WallpaperScreen(id: screen.id, name: screen.name, portrait: portrait,
                                            detail: WallpaperScreen.detail(current: screen.current, place: place),
                                            thumb: same ?? screen.current.flatMap { WallpaperScreen.thumbnail($0, size: portrait ? 336 : 900) },
                                            displayUUID: screen.displayUUID, file: screen.current))
            }
            return rows
        }
        let rows = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        if let rows, !Task.isCancelled { screens = rows }
    }

    /// A small picture for each pick, and how many images My folder holds, off the main thread.
    private func readPicks() async {
        let mine = settings.themeFolders.map { URL(filePath: $0) }, order = settings.order, seed = settings.seed, theme = look.themeID
        let owner = try? ThemeCoordinator.production(), store = owner?.store, shipped = owner?.shipped?.wallpapers
        let read = await Task.detached {
            var picks = Picks()
            let images = WallpaperSettings.imageLists([mine], order: order, seed: seed)[mine] ?? []
            picks.count = images.count
            picks.mine = images.first.flatMap { WallpaperScreen.thumbnail($0) }
            let shape = WallpaperSwitch.shapes.shape
            if let browsed = try? store?.browse(theme, shape: shape) {
                let pictured = shipped?.browsing(browsed, shape: shape) ?? browsed
                picks.theme = pictured.images.first.flatMap { WallpaperScreen.thumbnail(URL(filePath: $0)) }
            }
            return picks
        }.value
        if !Task.isCancelled { picks = read }
    }
}

/// A picture filling its frame, or `whole` inside it: an upright screen's.
struct WallpaperPicture: View {
    @Environment(\.ink) private var ink
    let image: NSImage?
    var whole = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ink.style.radii.control)
        Color.clear
            .overlay {
                if let image { Image(nsImage: image).resizable().aspectRatio(contentMode: whole ? .fit : .fill) }
                else { Image(systemName: "photo").foregroundStyle(ink.muted) }
            }
            .background(ink.tile).clipShape(shape).overlay { shape.strokeBorder(ink.line) }
            .accessibilityHidden(true)
    }
}

/// A screen's card takes an image file dropped on it, from Browse all or Finder, ringed while one is over it.
private struct TakesPicture: ViewModifier {
    let radius: CGFloat
    let take: (URL) -> Void
    @State private var over = false

    func body(content: Content) -> some View {
        content
            .dropDestination(for: URL.self) { urls, _ in
                guard let image = urls.first(where: { $0.isFileURL && WallpaperCycle.isImage($0) }) else { return false }
                take(image)
                return true
            } isTargeted: { over = $0 }
            .focusBorder(on: over, radius: radius)
    }
}

extension View {
    func takesPicture(radius: CGFloat, _ take: @escaping (URL) -> Void) -> some View { modifier(TakesPicture(radius: radius, take: take)) }
}

/// One screen on the Wallpapers page: its name, its wallpaper now and where that sits in the cycle.
struct WallpaperScreen: Identifiable, @unchecked Sendable {
    let id: UInt32
    let name: String
    let portrait: Bool
    /// "dunes.jpg · 3 of 12", or why it is not in the cycle.
    let detail: String
    let thumb: NSImage?
    let displayUUID: String?
    /// The picture `thumb` was made from.
    let file: URL?

    nonisolated init(id: UInt32, name: String, portrait: Bool, detail: String, thumb: NSImage?, displayUUID: String? = nil, file: URL? = nil) {
        self.id = id
        self.name = name
        self.portrait = portrait
        self.detail = detail
        self.thumb = thumb
        self.displayUUID = displayUUID
        self.file = file
    }

    /// The screens now by name alone, before any picture is read.
    @MainActor static func named() -> [WallpaperScreen] {
        NSScreen.screens.map {
            WallpaperScreen(id: number($0) ?? 0, name: $0.localizedName, portrait: WallpaperSwitch.shape(of: $0) == .portrait,
                            detail: " ", thumb: nil, displayUUID: DisplayIdentity.uuid(of: $0), file: WallpaperSwitch.current(on: $0))
        }
    }

    /// The name the person gave it, or the system's while two screens share one identity.
    @MainActor func label(among shown: [WallpaperScreen], nicknames: DisplayNicknames = .shared) -> String {
        let unique = shown.filter { $0.displayUUID == displayUUID }.count == 1
        return nicknames.label(systemName: name, displayUUID: unique ? displayUUID : nil)
    }

    nonisolated static func detail(current: URL?, place: (place: Int, count: Int)?) -> String {
        guard let current else { return "No wallpaper file" }
        let name = current.lastPathComponent
        return place.map { "\(name) · \($0.place) of \($0.count)" } ?? "\(name) · not in the cycle"
    }

    nonisolated static func number(_ screen: NSScreen) -> UInt32? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// A 160 px picture of the image from its file, made once per file: the two picks' small ones.
    /// Another `size` (a screen's card, Themes' preview) is made each time, not kept: its view holds the one it shows.
    nonisolated static func thumbnail(_ url: URL, size: Int = 160) -> NSImage? {
        let key = url.path as NSString
        if size == 160, let made = thumbnails.object(forKey: key) { return made }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                                                         kCGImageSourceCreateThumbnailWithTransform: true,
                                                                         kCGImageSourceThumbnailMaxPixelSize: size] as CFDictionary)
        else { return nil }
        let made = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        if size == 160 { thumbnails.setObject(made, forKey: key) }
        return made
    }

    nonisolated(unsafe) private static let thumbnails: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.countLimit = 16
        return cache
    }()
}
