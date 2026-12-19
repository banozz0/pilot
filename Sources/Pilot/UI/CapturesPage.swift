import AppKit
import PilotCore
import SwiftUI

/// Tools › Captures (spec `capture.html`, Q157), in tabs (page map, Sven 2026-10-17; simplify-pages T13). Each tab holds
/// only what is about it (pages-fill, Sven 2026-11-25: "recording blocks shouldnt be next to screen capture settings").
/// Capture: how a capture ends, the daily keys, the folder, the capture
/// options, the other capture keys and the zoom box's key and skipped apps (spec zoom-box). Recording: what a recording hears, its count down, its two keys, the Recordings
/// folder and its quality. The newest captures are on History. Every row has an ⓘ; a key's is the line Binds shows for
/// it. Each setting's row is tagged with its `pilot` key, so a search result lands on it and rings it (T6); the search
/// opens the page's first tab, so a ringed row on Recording turns the page to Recording (`recordingKeys`).
struct CapturesPage: View {
    @Bindable var store: CaptureSettingsStore
    var bar: BarItemsStore = .shared
    @Environment(AppWindowModel.self) private var window: AppWindowModel?
    /// The zoom box's settings are the engine's (PilotSettings); a render without one leaves its block out.
    @Environment(Engine.self) private var engine: Engine?
    @Environment(\.landingRing) private var ring

    /// The Recording tab rather than Capture.
    var recording = false

    init(store: CaptureSettingsStore = .shared, recording: Bool = false) {
        self.store = store; self.recording = recording
    }

    static let note = "The capture keys freeze the screen and capture with Pilot."

    /// What each row does, the ⓘ's words.
    enum Info {
        static let menu = "Where Capture's own item sits: the macOS menu bar, the top bar or both. A click lists every capture with its key; while recording it shows the time, with Stop and Pause."
        static let hideIcons = "Leaves the desktop icons out of captures and recordings. The desktop itself stays as it is."
        static let afterCapture = "What a capture or a recording does once saved: shows a thumbnail, opens its editor (a recording's is the video editor), or only copies it."
        static let thumbnailPlace = "Where on the screen the thumbnail shows: a corner or the middle."
        static let autoScroll = "A scrolling capture scrolls the page for you until you move the pointer off it or scroll yourself; then you scroll on by hand. Done or Return keeps what it caught, Cancel or Esc throws it away. Off, you scroll yourself."
        static let delay = "How long After a delay counts down before the screen freezes."
        static let sound = "What a recording hears: nothing, the Mac's own sound, the microphone or both."
        static let countdown = "How long a recording counts down before it starts. Escape cancels it. The recording toolbar's gear has it too."
        static let cameraBackground = "What is behind you in the camera's bubble or window: the room, the room blurred, or a picture. Found on this Mac, and only while the camera runs."
        static let cameraPicture = "The picture behind you when Background is Your picture. With none, or one that is gone, the room is blurred."
        static let cameraFilter = "Colours the whole camera picture: black and white, or warm."
        static let bubbleShape = "The camera bubble's outline in a screen recording. Drag the bubble near an edge and it snaps to it."
        static let quality = "How sharp a recording is. Higher keeps more detail and makes a bigger file."
        static let resolution = "Retina pixels records every pixel of a Retina screen; 1x records at half that, a smaller file."
        static let frameRate = "Frames a second: 60 is smoother, 30 makes a smaller file."
        static let showClicks = "Rings each click of a new recording in the video you share or export, so a viewer sees where you clicked. Click ring in the video editor turns it on or off for one recording."
        static let capturesFolder = "Where captures are saved. Show opens it, Change picks another, Default goes back to ~/Pictures/Pilot."
        static let recordingsFolder = "Where recordings are saved. Show opens it, Change picks another, Default goes back to ~/Movies/Pilot."
    }

    /// The keys Capture's first block shows: Capture tool (the capture box), Area, Window and Full screen; the rest are
    /// under More capture keys.
    static let frontKeys = 4

    /// The settings whose rows are on Recording; every other tagged row is on Capture. A row moved to another tab moves
    /// here too, so the landing ring still finds it.
    static let recordingKeys: Set<String> = ["capture.audio", "capture.countdown", "capture.recordingsFolder",
                                             "capture.recordQuality", "capture.recordResolution", "capture.recordFPS", "capture.showClicks",
                                             "capture.cameraBackground", "capture.cameraPicture", "capture.cameraFilter", "capture.bubbleShape"]

    var body: some View {
        KitLanding { KitPage { if recording { recordingTab } else { captureTab } } }
        .onChange(of: ring, initial: true) { follow(ring) }
    }

    /// A ringed setting on Recording while Capture shows: the window turns to Recording, whose landing scrolls to the row.
    private func follow(_ key: String?) {
        guard let key, Self.recordingKeys.contains(key), !recording, let window else { return }
        window.sections[.captures] = .recording
    }

    /// Capture's front: After capture, Capture tool and the three daily keys, the folder, then the capture options and the
    /// other capture keys, each a place a link or the search lands on.
    @ViewBuilder private var captureTab: some View {
        CapturePreview(after: store.settings.afterCapture, place: store.settings.thumbnailPlace)
        KitBlock(title: "Capture", symbol: "camera.viewfinder", note: Self.note) {
            BlockRow(first: true) {
                label("After capture", Info.afterCapture)
                Segments(selection: $store.settings.afterCapture, options: [(.thumbnail, "Thumbnail"), (.editor, "Open editor"), (.copy, "Copy only")],
                         label: "After capture")
            }
            .landingRing("capture.afterCapture")
            keyRows(Array(Self.keys.prefix(Self.frontKeys)))
        }
        KitBlock(title: "Folder", symbol: "folder") { folderRow("Captures", kind: .capture, info: Info.capturesFolder).landingRing("capture.folder") }
        KitBlock(title: AppSection.captureOptions.title, symbol: "slider.horizontal.3") { options }.id(AppSection.captureOptions)
        KitBlock(title: AppSection.captureKeys.title, symbol: "keyboard") { keyRows(Array(Self.keys.dropFirst(Self.frontKeys)), first: true) }
            .id(AppSection.captureKeys)
        if let engine { zoomBox(engine.settings) }
    }

    /// The zoom box (spec zoom-box; on Captures, Sven 2026-12-19): its key, drag-to-move's greyed with the line naming
    /// Tiling › Mouse and motion, and while it is on, what a zoom does (zoomNote) and the apps where the key and a drag
    /// reach the app.
    private func zoomBox(_ settings: PilotSettings) -> some View {
        @Bindable var settings = settings
        return KitBlock(title: AppSection.zoomBox.title, symbol: "plus.magnifyingglass", note: settings.zoomModifier == .off ? nil : Self.zoomNote) {
            BlockRow(first: true) {
                MouseDragSection.keyRow($settings.zoomModifier, MouseDragSection.zoomLabel, tip: MouseDragSection.zoomTip,
                                        other: settings.dragModifier, zoom: true)
            }
            .landingRing(ZoomBoxKey.modifierKey)
            if settings.zoomModifier != .off { AppSkipRow.zoom(settings).landingRing(ZoomBoxKey.skipKey) }
        }
        .id(AppSection.zoomBox)
    }

    /// The capture options: the Capture menu, hidden icons, the thumbnail's place, scrolling and the delay.
    @ViewBuilder private var options: some View {
        BlockRow(first: true) {
            label("Capture menu", Info.menu)
            Segments(selection: menuPlace, options: [(nil, "Off"), (.menuBar, "Menu bar"), (.topBar, "Top bar"), (.both, "Both")], label: "Capture menu")
        }
        BlockRow { Toggle("Hide desktop icons in captures and recordings", isOn: $store.settings.hideDesktopIcons).toggleStyle(.pilotSwitchRow(info: Info.hideIcons)) }
            .landingRing("capture.hideDesktopIcons")
        if store.settings.afterCapture == .thumbnail {
            BlockRow {
                label("Thumbnail place", Info.thumbnailPlace)
                Picker("Thumbnail place", selection: $store.settings.thumbnailPlace) {
                    ForEach(CaptureSettings.ThumbnailPlace.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            .landingRing("capture.thumbnailPlace")
        }
        BlockRow { Toggle("Scrolling captures: Pilot scrolls for you", isOn: $store.settings.autoScroll).toggleStyle(.pilotSwitchRow(info: Info.autoScroll)) }
            .landingRing("capture.autoScroll")
        BlockRow {
            label("Delay", Info.delay)
            Segments(selection: $store.settings.delay, options: [(3, "3 s"), (5, "5 s"), (10, "10 s")], label: "Delay")
        }
        .landingRing("capture.delay")
    }

    /// Recording's front: what it hears, its count down and its two keys, the folder, then its quality (a place).
    @ViewBuilder private var recordingTab: some View {
        KitBlock(title: "Recording", symbol: "record.circle", note: Self.recordNote) {
            BlockRow(first: true) {
                label("Sound", Info.sound)
                Segments(selection: $store.settings.audio, options: [(.none, "None"), (.system, "Mac"), (.mic, "Microphone"), (.both, "Both")],
                         label: "Sound")
            }
            .landingRing("capture.audio")
            BlockRow {
                label("Count down first", Info.countdown)
                Segments(selection: $store.settings.countdown, options: CaptureBox.timers.map { ($0, $0 == 0 ? "Off" : "\($0) s") },
                         label: "Count down first")
            }
            .landingRing("capture.countdown")
            keyRows(Self.recordKeys)
        }
        KitBlock(title: "Camera", symbol: "web.camera", note: Self.cameraNote) { camera }
        KitBlock(title: "Folder", symbol: "folder") {
            folderRow("Recordings", kind: .recording, info: Info.recordingsFolder).landingRing("capture.recordingsFolder")
        }
        KitBlock(title: AppSection.recordingQuality.title, symbol: "dial.medium") { quality }.id(AppSection.recordingQuality)
    }

    static let cameraNote = "The recording toolbar turns the camera on; it is off each time the toolbar opens."

    /// The camera: what is behind the person, the picture for it, its filter and the bubble's shape.
    @ViewBuilder private var camera: some View {
        BlockRow(first: true) {
            label("Background", Info.cameraBackground)
            Picker("Background", selection: $store.settings.cameraBackground) {
                ForEach(CaptureSettings.CameraBackground.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .labelsHidden().fixedSize()
        }
        .landingRing("capture.cameraBackground")
        if store.settings.cameraBackground == .picture {
            BlockRow {
                HStack(spacing: 6) {
                    TitledText(title: Text("Picture"), detail: store.settings.cameraPicture.map { PilotCapture.shortPath(URL(filePath: $0)) } ?? "None picked")
                    InfoMark(text: Info.cameraPicture)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Button("Choose…") { CameraLook.choose(for: store) }.buttonStyle(.pilot)
            }
            .landingRing("capture.cameraPicture")
        }
        BlockRow {
            label("Filter", Info.cameraFilter)
            Segments(selection: $store.settings.cameraFilter, options: CaptureSettings.CameraFilter.allCases.map { ($0, $0.title) }, label: "Filter")
        }
        .landingRing("capture.cameraFilter")
        BlockRow {
            label("Bubble shape", Info.bubbleShape)
            Segments(selection: $store.settings.bubbleShape, options: CaptureSettings.BubbleShape.allCases.map { ($0, $0.title) }, label: "Bubble shape")
        }
        .landingRing("capture.bubbleShape")
    }

    /// The recording quality: quality, resolution, frame rate and clicks.
    @ViewBuilder private var quality: some View {
        BlockRow(first: true) {
            label("Quality", Info.quality)
            Segments(selection: $store.settings.recordQuality, options: [(.standard, "Standard"), (.high, "High"), (.best, "Best")], label: "Quality")
        }
        .landingRing("capture.recordQuality")
        BlockRow {
            label("Resolution", Info.resolution)
            Segments(selection: $store.settings.recordResolution, options: [(.native, "Retina pixels"), (.points, "1x")], label: "Resolution")
        }
        .landingRing("capture.recordResolution")
        BlockRow {
            label("Frame rate", Info.frameRate)
            Segments(selection: $store.settings.recordFPS, options: [(30, "30 fps"), (60, "60 fps")], label: "Frame rate")
        }
        .landingRing("capture.recordFPS")
        BlockRow { Toggle("Show clicks", isOn: $store.settings.showClicks).toggleStyle(.pilotSwitchRow(info: Info.showClicks)) }
            .landingRing("capture.showClicks")
    }

    /// Capture's bar item as Capture menu's pick (P69): off, or on where it is placed; the Menu bar page edits the same entry.
    private var menuPlace: Binding<BarPlacement?> {
        Binding {
            let entry = bar.settings.entry(.capture)
            return entry.on ? entry.placement : nil
        } set: { place in
            if let place { bar.settings.set(.capture, placement: place) }
            bar.settings.set(.capture, on: place != nil)
        }
    }

    /// A row's label with its ⓘ, taking the row's spare width.
    private func label(_ title: String, _ info: String) -> some View {
        HStack(spacing: 6) { Text(title); InfoMark(text: info) }.frame(maxWidth: .infinity, alignment: .leading)
    }

    /// One row per key, its ⓘ the line Binds shows for the action.
    private func keyRows(_ keys: [(id: String, title: String)], first: Bool = false) -> some View {
        ForEach(Array(keys.enumerated()), id: \.element.id) { i, row in
            BlockRow(first: first && i == 0) { label(row.title, Abilities.what(row.id, label: row.title)); BindKey(action: row.id) }
        }
    }

    static let keys: [(id: String, title: String)] = [
        ("captures.tool", "Capture tool"), ("captures.area", "Area"), ("captures.activeWindow", "Window"), ("captures.fullscreen", "Full screen"),
        ("captures.scrolling", "Scrolling"), ("captures.scrollingUp", "Scrolling, upward"),
        ("captures.ocr", "Read text and QR codes"),
        ("captures.subject", "A subject, background removed"), ("captures.pickColour", "Pick a colour"),
        ("captures.repeatArea", "The last area again"), ("captures.delayed", "After a delay"),
        ("captures.editLast", "Edit the last capture"),
    ]

    static let recordKeys: [(id: String, title: String)] = [
        ("captures.screenRecording", "Record, and stop"), ("captures.pauseRecording", "Pause and resume"),
    ]

    /// What a zoom does once it is up (spec zoom-box-2 T5), shown while the zoom key is set.
    static let zoomNote = "While you're zoomed in, scroll to zoom in or out. Press Space to freeze the picture, then draw on it, add text, or press ⌘C to copy it or ⌘S to save it. On a frozen picture, press W or K for a white or black board."
    static let recordNote = "Pick a screen, a window or an area, then it records into an .mp4. The time shows on Capture's item or the top bar, with Stop and Pause."

    private func folderRow(_ title: String, kind: CaptureKind, info: String) -> some View {
        let folder = store.folder(kind)
        return BlockRow(first: true) {
            HStack(spacing: 6) { TitledText(title: Text(title), detail: PilotCapture.shortPath(folder)); InfoMark(text: info) }
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Show") {
                try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                NSWorkspace.shared.open(folder)
            }.buttonStyle(.pilot)
            Button("Change…") { choose(kind) }.buttonStyle(.pilot)
            if (kind == .capture ? store.settings.capturesFolder : store.settings.recordingsFolder) != nil {
                Button("Default") { set(kind, nil) }.buttonStyle(.pilot)
            }
        }
    }

    private func set(_ kind: CaptureKind, _ path: String?) {
        if kind == .capture { store.settings.capturesFolder = path } else { store.settings.recordingsFolder = path }
    }

    /// Panels begin rather than run modal, so the main run loop and the tap keep going while one is open.
    private func choose(_ kind: CaptureKind) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = store.folder(kind)
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            set(kind, url.path(percentEncoded: false))
        }
    }
}

/// Capture's preview (simplify-pages T27, the prototype's): a screen in small (MiniDesktop) and what After capture does
/// on it: the thumbnail at its place (Capture options' Thumbnail place), the capture's editor over the windows, or Copied.
struct CapturePreview: View {
    @Environment(\.ink) private var ink
    let after: CaptureSettings.AfterCapture
    let place: CaptureSettings.ThumbnailPlace

    /// Short enough that Capture's front still fits the window's first size (660 tall) in both styles.
    static let height: CGFloat = 104
    /// In a big window it grows with the page, a tenth of its width up to `most` (wide-pages: at 104 pt across a
    /// 1500 pt page its two windows were thin bars).
    static let most: CGFloat = 160

    var body: some View {
        HeightOfWidth(least: Self.height, most: Self.most) {
            MiniDesktop(windows: ["Zen", "Notes"], inner: 16, outer: 20, focused: nil)
                .overlay(alignment: alignment) { result.padding(10) }
        }
            .animation(Kit.change, value: after)
            .animation(Kit.change, value: place)
    }

    private var alignment: Alignment {
        guard after == .thumbnail else { return .center }
        return switch place {
        case .bottomRight: .bottomTrailing
        case .bottomLeft: .bottomLeading
        case .topRight: .topTrailing
        case .topLeft: .topLeading
        case .middle: .center
        }
    }

    @ViewBuilder private var result: some View {
        let shape = RoundedRectangle(cornerRadius: ink.radius(5), style: .continuous)
        switch after {
        case .thumbnail:
            // The thumbnail's card in small: ThumbnailStack.card's 4:3 on its hairline.
            lines([0.7, 0.5]).frame(width: 56, height: 56 * ThumbnailStack.card.height / ThumbnailStack.card.width)
                .background(ink.surface, in: shape).overlay { shape.strokeBorder(ink.line2, lineWidth: 1) }
        case .editor:
            VStack(spacing: 0) {
                HStack(spacing: 5) {
                    Image(systemName: "viewfinder"); Text("Capture editor"); Spacer(); Image(systemName: "xmark")
                }
                .font(ink.ui(8.5, .medium)).foregroundStyle(ink.text2).padding(.horizontal, 7).frame(height: 16)
                shape.fill(ink.selected).padding(6)
            }
            .frame(width: 150, height: 76).background(ink.surface, in: shape).overlay { shape.strokeBorder(ink.line3, lineWidth: 1) }
        case .copy:
            Label("Copied", systemImage: "checkmark").font(ink.ui(10.5, .medium)).foregroundStyle(ink.text)
                .padding(.horizontal, 10).frame(height: 24).background(ink.surface, in: Capsule()).overlay { Capsule().strokeBorder(ink.line3, lineWidth: 1) }
        }
    }

    private func lines(_ shares: [Double]) -> some View {
        VStack(alignment: .leading, spacing: 5) { ForEach(shares, id: \.self) { Capsule().fill(ink.line2).frame(width: 46 * $0, height: 3) } }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(8)
    }
}

/// Its one child as wide as offered and a tenth of that tall, `least` to `most` (wide-pages): CapturePreview's height
/// in a big window, 104 pt wherever the page is narrower than 1040.
private struct HeightOfWidth: Layout {
    let least: CGFloat
    let most: CGFloat

    private func height(_ width: CGFloat) -> CGFloat { min(max(width / 10, least), most) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? least * 10
        return CGSize(width: width, height: height(width))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews { subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
    }
}
