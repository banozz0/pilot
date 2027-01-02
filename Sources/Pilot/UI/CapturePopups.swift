import PilotCore
import SwiftUI

/// The Captures page's popups: what is set once, built while it is open.
struct CapturesPopup: View {
    let popup: CapturesPageState.Popup
    let store: CaptureSettingsStore
    let pictures: CameraPictures

    var body: some View {
        switch popup {
        case .keys: CaptureKeysPopup()
        case .options: CaptureOptionsPopup(store: store)
        case .recording: RecordingPopup(store: store)
        case .camera: CameraPopup(store: store, pictures: pictures)
        case .talk: TalkMarkupPopup(store: store)
        }
    }
}

/// A row's label with its ⓘ, taking the row's spare width.
private struct InfoLabel: View {
    let title: String, info: String
    init(_ title: String, _ info: String) { (self.title, self.info) = (title, info) }
    var body: some View { HStack(spacing: 6) { Text(title); InfoMark(text: info) }.frame(maxWidth: .infinity, alignment: .leading) }
}

/// The capture keys the front leaves out.
private struct CaptureKeysPopup: View {
    @Environment(\.ink) private var ink
    var body: some View {
        SettingsPopup(title: "More capture keys", detail: CapturesPage.note, symbol: "keyboard", size: CGSize(width: 760, height: 368)) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                ForEach(CapturesPage.keys.dropFirst(CapturesPage.frontKeys), id: \.id) { key in
                    HStack(spacing: 10) { InfoLabel(key.title, Abilities.what(key.id, label: key.title)).lineLimit(1); BindKey(action: key.id) }
                        .padding(.horizontal, 12).frame(height: 50)
                        .background(ink.raised, in: .rect(cornerRadius: ink.radius(8)))
                }
            }
        }
    }
}

private struct CaptureOptionsPopup: View {
    @Bindable var store: CaptureSettingsStore
    var bar: BarItemsStore = .shared

    var body: some View {
        SettingsPopup(title: AppSection.captureOptions.title, symbol: "slider.horizontal.3", size: CGSize(width: 600, height: 330)) {
            PopupCard {
                BlockRow(first: true) {
                    InfoLabel("Capture menu", CapturesPage.Info.menu)
                    Segments(selection: menuPlace, options: [(nil, "Off"), (.menuBar, "Menu bar"), (.topBar, "Top bar"), (.both, "Both")], label: "Capture menu")
                }
                BlockRow {
                    InfoLabel("Delay", CapturesPage.Info.delay)
                    Segments(selection: $store.settings.delay, options: [(3, "3 s"), (5, "5 s"), (10, "10 s")], label: "Delay")
                }
                .landingRing("capture.delay")
                BlockRow { Toggle("Hide desktop icons in captures and recordings", isOn: $store.settings.hideDesktopIcons).toggleStyle(.pilotSwitchRow(info: CapturesPage.Info.hideIcons)) }
                    .landingRing("capture.hideDesktopIcons")
                BlockRow { Toggle("Scrolling captures: Pilot scrolls for you", isOn: $store.settings.autoScroll).toggleStyle(.pilotSwitchRow(info: CapturesPage.Info.autoScroll)) }
                    .landingRing("capture.autoScroll")
            }
        }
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
}

private struct RecordingPopup: View {
    @Bindable var store: CaptureSettingsStore

    var body: some View {
        SettingsPopup(title: "Recording", detail: CapturesPage.recordNote, symbol: "record.circle", size: CGSize(width: 600, height: 432)) {
            VStack(spacing: 12) {
                PopupCard {
                    BlockRow(first: true) {
                        InfoLabel("Count down first", CapturesPage.Info.countdown)
                        Segments(selection: $store.settings.countdown, options: CaptureBox.timers.map { ($0, $0 == 0 ? "Off" : "\($0) s") }, label: "Count down first")
                    }
                    .landingRing("capture.countdown")
                    BlockRow { Toggle("Show clicks", isOn: $store.settings.showClicks).toggleStyle(.pilotSwitchRow(info: CapturesPage.Info.showClicks)) }
                        .landingRing("capture.showClicks")
                }
                PopupCard {
                    BlockRow(first: true) {
                        InfoLabel("Quality", CapturesPage.Info.quality)
                        Segments(selection: $store.settings.recordQuality, options: [(.standard, "Standard"), (.high, "High"), (.best, "Best")], label: "Quality")
                    }
                    .landingRing("capture.recordQuality")
                    BlockRow {
                        InfoLabel("Resolution", CapturesPage.Info.resolution)
                        Segments(selection: $store.settings.recordResolution, options: [(.native, "Retina pixels"), (.points, "1x")], label: "Resolution")
                    }
                    .landingRing("capture.recordResolution")
                    BlockRow {
                        InfoLabel("Frame rate", CapturesPage.Info.frameRate)
                        Segments(selection: $store.settings.recordFPS, options: [(30, "30 fps"), (60, "60 fps")], label: "Frame rate")
                    }
                    .landingRing("capture.recordFPS")
                }
            }
        }
    }
}

private struct TalkMarkupPopup: View {
    @Bindable var store: CaptureSettingsStore

    var body: some View {
        SettingsPopup(title: CapturesPage.talkKey.title, detail: CapturesPage.talkNote, symbol: "mic.and.signal.meter", size: CGSize(width: 600, height: 284)) {
            PopupCard {
                BlockRow(first: true) { Toggle("Also record the screen", isOn: $store.settings.talkRecords).toggleStyle(.pilotSwitchRow(info: CapturesPage.Info.talkRecords)) }
                    .landingRing("capture.talkRecords")
                BlockRow { Toggle("Start by voice", isOn: $store.settings.talkByVoice).toggleStyle(.pilotSwitchRow(info: CapturesPage.Info.talkByVoice)) }
                    .landingRing("capture.talkByVoice")
            }
        }
    }
}

/// The camera as a recording shows it: a drawn person on the picked background, in the bubble's shape.
private struct CameraPopup: View {
    @Environment(\.ink) private var ink
    let store: CaptureSettingsStore
    let pictures: CameraPictures

    var body: some View {
        let now = CameraLook(store.settings)
        SettingsPopup(title: "Camera", detail: CapturesPage.cameraNote, symbol: "web.camera", size: CGSize(width: 820, height: 532)) {
            HStack(alignment: .top, spacing: 22) {
                VStack(spacing: 20) {
                    picture(now, CGSize(width: 250, height: 250)).clipShape(bubble(store.settings.bubbleShape, 250))
                        .accessibilityElement().accessibilityLabel("The camera with \(now.background.title) behind you")
                    group("Bubble shape", CapturesPage.Info.bubbleShape) {
                        HStack(spacing: 12) {
                            ForEach(CaptureSettings.BubbleShape.allCases, id: \.self) { shape in
                                tile(shape.title, store.settings.bubbleShape == shape, 72) { bubble(shape, 38).fill(ink.accent).frame(width: 38, height: 38) } act: { store.settings.bubbleShape = shape }
                            }
                        }
                    }
                    .landingRing("capture.bubbleShape")
                }
                .frame(width: 250)
                VStack(alignment: .leading, spacing: 18) {
                    group("Background", CapturesPage.Info.cameraBackground) {
                        Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                            GridRow { ForEach([CaptureSettings.CameraBackground.none, .blur, .studio, .sunset], id: \.self, content: background) }
                            GridRow { background(.ocean); background(.night); background(.picture).gridCellColumns(2) }
                        }
                    }
                    .landingRing("capture.cameraBackground")
                    .landingRing("capture.cameraPicture")
                    group("Filter", CapturesPage.Info.cameraFilter) {
                        HStack(spacing: 12) {
                            ForEach(CaptureSettings.CameraFilter.allCases, id: \.self) { filter in
                                tile(filter.title, now.filter == filter, 84) {
                                    picture(CameraLook(background: now.background, picture: now.picture, filter: filter), CGSize(width: 160, height: 84))
                                } act: { store.settings.cameraFilter = filter }
                            }
                        }
                    }
                    .landingRing("capture.cameraFilter")
                }
            }
        }
    }

    /// Your picture asks for one when it has none, and Choose… picks another.
    @ViewBuilder private func background(_ background: CaptureSettings.CameraBackground) -> some View {
        let own = store.settings.cameraPicture, on = store.settings.cameraBackground == background
        if background == .picture {
            tile(background.title, on, 84) {
                if let own { picture(CameraLook(background: .picture, picture: own), CGSize(width: 250, height: 84)) } else { Image(systemName: "photo.badge.plus").font(ink.ui(22)).foregroundStyle(ink.text2) }
            } act: {
                if own == nil { CameraLook.choose(for: store) } else { store.settings.cameraBackground = .picture }
            }
            .help(own.map { PilotCapture.shortPath(URL(filePath: $0)) } ?? CapturesPage.Info.cameraPicture)
            .overlay(alignment: .topTrailing) {
                if own != nil { Button("Choose…") { CameraLook.choose(for: store) }.buttonStyle(.pilot).accessibilityLabel("Choose another picture").padding(8) }
            }
        } else {
            tile(background.title, on, 84) { picture(CameraLook(background: background), CGSize(width: 116, height: 84)) } act: { store.settings.cameraBackground = background }
        }
    }

    private func picture(_ look: CameraLook, _ size: CGSize) -> some View {
        ZStack {
            ink.raised
            if let image = pictures.image(look, size) { Image(nsImage: image).resizable().aspectRatio(contentMode: .fill) }
        }
        .frame(maxWidth: size.width).frame(height: size.height).clipped()
    }

    private func bubble(_ shape: CaptureSettings.BubbleShape, _ side: CGFloat) -> RoundedRectangle {
        RoundedRectangle(cornerRadius: shape == .circle ? side / 2 : side * 0.22, style: shape == .circle ? .circular : .continuous)
    }

    private func group(_ title: String, _ info: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) { Text(title).font(ink.ui(13, .semibold)).foregroundStyle(ink.text); InfoMark(text: info) }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func tile(_ title: String, _ on: Bool, _ height: CGFloat, @ViewBuilder _ picture: () -> some View, act: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: ink.radius(8), style: .continuous)
        return Button(action: act) {
            VStack(spacing: 6) {
                ZStack { ink.raised; picture() }.frame(maxWidth: .infinity).frame(height: height).clipShape(shape)
                    .overlay { shape.strokeBorder(on ? ink.accent : ink.line2, lineWidth: on ? 2 : 1) }
                Text(title).font(ink.ui(12, on ? .semibold : .regular)).foregroundStyle(on ? ink.text : ink.text2).lineLimit(1)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.kitPress).accessibilityLabel(title).accessibilityAddTraits(on ? .isSelected : [])
    }
}
