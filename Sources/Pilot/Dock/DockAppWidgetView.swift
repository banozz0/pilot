import AppKit
import PilotCore
import SwiftUI

/// The widget's words as the icon's accessibility value, read after the app's name, on the minute's tick the widget
/// draws on, so VoiceOver says what the widget shows: nothing for a small box that shows the icon.
struct DockAppWidgetWords: ViewModifier {
    let app: DockApp
    let widget: DockAppWidget?

    func body(content: Content) -> some View {
        if let widget {
            TimelineView(.everyMinute) { context in
                let face = DockAppWidgetView.face(app, widget, now: context.date)
                let icon = widget.size == .box && !DockAppWidgetView.shows(app, widget)
                content.accessibilityValue(icon ? "" : "\(face.label), \(face.value)")
            }
        } else {
            content
        }
    }
}

/// What an app's widget shows, as the app that reads it sends it to the Dock page's own dock.
struct DockAppSaid: Codable, Equatable {
    var face: DockAppFace
    /// Weather's sky, a symbol.
    var symbol: String?
    /// Music's: how far into the track, and its cover, small.
    var share: Double?
    var art: Data?
}

extension EnvironmentValues {
    /// Set on the Dock page's own dock: what each app's widget says, by bundle id. One that is not in it has nothing to
    /// show, and none reads anything. Nil everywhere else.
    @Entry var dockAppSaid: [String: DockAppSaid]? = nil
}

/// The widget in the place of an app's icon (spec dock-widgets; Sven, 2027-01-01: "dock widgets should replace the app
/// icon i think not sit beside it"): a small box the icon's size or a rectangle three icon places wide, on a tile in the
/// ink with a hairline ring, a small capitals label over a value (Q214 B), in the theme's colours. With nothing to show
/// (`shows`) the box is the app's icon as ever, and the rectangle has the icon where a cover stands, before its words.
/// Calendar reads DockCalendar (never asking), Music what NowPlaying hears from that app, Weather the weather extension's
/// bar answer. Each redraws on its reader's change, and the words that count down (Calendar's minutes, Music's progress
/// line) on a minute's tick, never per frame. Its width is fixed by its size, so a reading never changes the pill's.
struct DockAppWidgetView: View, @MainActor Animatable {
    @Environment(\.ink) private var ink
    @Environment(\.dockAppSaid) private var said
    let app: DockApp
    let widget: DockAppWidget
    /// The icon's side as drawn now, magnified or not, and the gap between icons: the widget is measured in their places (DockRow).
    var icon: CGFloat
    let gap: CGFloat
    /// The app's icon, in the theme's colours where the dock's are.
    let image: NSImage
    var calendar: DockCalendar = .shared
    var player: NowPlaying = .shared
    var extensionBar: ExtensionBar = .shared
    /// Whether it holds NowPlaying's watch while it shows; a render reads a stand-in track and starts nothing.
    var watches = true

    /// The magnification's spring carries its words along with its tile.
    var animatableData: CGFloat {
        get { icon }
        set { icon = newValue }
    }

    /// Its width: its places less the last gap.
    static func width(_ size: DockAppWidgetSize, icon: CGFloat, gap: CGFloat) -> CGFloat {
        CGFloat(size.places) * icon + CGFloat(size.places - 1) * gap
    }

    /// What `app`'s `widget` says at `now`: its words for `pilot dock`, VoiceOver and the drawing alike.
    static func face(_ app: DockApp, _ widget: DockAppWidget, now: Date, calendar: DockCalendar = .shared, player: NowPlaying = .shared,
                     extensionBar: ExtensionBar = .shared) -> DockAppFace {
        switch widget.kind {
        case .calendar: return DockAppFace.calendar(calendar.access == .granted ? calendar.events : nil, now: now, size: widget.size)
        case .music:
            let track = player.track(in: app)
            return DockAppFace.music(title: track?.title, artist: track?.artist ?? "", app: app.name)
        case .weather: return DockAppFace.weather(extensionBar.items.first { $0.id == "weather" }?.answer).face
        }
    }

    /// Whether `app`'s `widget` has something to show: Calendar may be read, a song plays in the app, the weather is known.
    static func shows(_ app: DockApp, _ widget: DockAppWidget, calendar: DockCalendar = .shared, player: NowPlaying = .shared,
                      extensionBar: ExtensionBar = .shared) -> Bool {
        switch widget.kind {
        case .calendar: calendar.access == .granted
        case .music: player.track(in: app).map { !$0.title.isEmpty } ?? false
        case .weather: DockAppFace.tells(extensionBar.items.first { $0.id == "weather" }?.answer)
        }
    }

    /// What it was told, on the Dock page's own dock.
    private var told: DockAppSaid? { app.bundleID.flatMap { said?[$0] } }
    private var shows: Bool { said == nil ? Self.shows(app, widget, calendar: calendar, player: player, extensionBar: extensionBar) : told != nil }

    private func face(at now: Date) -> DockAppFace {
        guard said != nil else { return Self.face(app, widget, now: now, calendar: calendar, player: player, extensionBar: extensionBar) }
        // The app's name is the dock's to say, not the sender's: a song with no artist has it as its label.
        if let told { return told.face.label.isEmpty ? DockAppFace(label: app.name, value: told.face.value, warn: told.face.warn) : told.face }
        return switch widget.kind {
        case .calendar: DockAppFace.calendar(nil, now: now, size: widget.size)
        case .music: DockAppFace.music(title: nil, artist: "", app: app.name)
        case .weather: DockAppFace.weather(nil).face
        }
    }

    /// The mockups' measures are at a 38 pt icon: each scales with the icon.
    private var k: CGFloat { icon / 38 }
    private var box: Bool { widget.size == .box }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 9 * k, style: .continuous) }

    var body: some View {
        // The watch is on the stack, which stays as its face comes and goes: a song that starts is heard while the icon stands here.
        ZStack {
            if shows { tile { content } } else if box { picture } else {
                tile {
                    HStack(spacing: 5 * k) {
                        picture
                        TimelineView(.everyMinute) { context in words(face(at: context.date), inset: false) }
                    }
                    .padding(.trailing, 6 * k)
                }
            }
        }
        .frame(width: Self.width(widget.size, icon: icon, gap: gap), height: icon)
        .accessibilityElement(children: .combine)
        .task(id: listens) { if listens { await player.watch() } }
        .task(id: unread) { if unread { await calendar.awaitAccess() } }
    }

    private var unread: Bool { widget.kind == .calendar && said == nil && calendar.access != .granted }
    private var listens: Bool { watches && widget.kind == .music && said == nil }

    private var picture: some View { Image(nsImage: image).resizable().interpolation(.high).frame(width: icon, height: icon) }

    private func tile(@ViewBuilder _ content: () -> some View) -> some View {
        content()
            .frame(width: Self.width(widget.size, icon: icon, gap: gap), height: icon)
            .background(shape.fill(ink.text.opacity(0.09)))
            .clipShape(shape)
            .overlay(shape.strokeBorder(ink.text.opacity(0.14), lineWidth: 1))
    }

    @ViewBuilder private var content: some View {
        switch widget.kind {
        case .calendar: calendarFace
        case .music:
            music(face(at: .now), art: said == nil ? player.art : told?.art.flatMap(NSImage.init(data:))) { width in
                if let share = told?.share { line(share, width: width) } else if said == nil, let track = player.track(in: app) { progress(track, width: width) }
            }
        case .weather: weather(face(at: .now), said == nil ? DockAppFace.weather(extensionBar.items.first { $0.id == "weather" }?.answer).symbol : told?.symbol)
        }
    }

    // MARK: Calendar

    private var calendarFace: some View {
        TimelineView(.everyMinute) { context in
            words(face(at: context.date))
                // Today's events again as the day turns.
                .onChange(of: Calendar.autoupdatingCurrent.startOfDay(for: context.date)) { if said == nil { calendar.follow(now: context.date) } }
        }
    }

    // MARK: Music

    @ViewBuilder private func music(_ face: DockAppFace, art: NSImage?, @ViewBuilder line: (CGFloat) -> some View) -> some View {
        if box {
            ZStack(alignment: .bottom) {
                if let art {
                    Image(nsImage: art).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "music.note").font(.system(size: 15 * k, weight: .semibold))
                        .foregroundStyle(ink.text).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                line(icon - 8 * k).padding(.bottom, 4 * k)
            }
        } else {
            HStack(spacing: 8 * k) {
                cover(art).frame(width: icon - 8 * k, height: icon - 8 * k)
                words(face, inset: false)
            }
            .padding(4 * k)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The rectangle's cover: the artwork, else a note on the ink's tile.
    private func cover(_ art: NSImage?) -> some View {
        let tile = RoundedRectangle(cornerRadius: 6 * k, style: .continuous)
        return Group {
            if let art {
                Image(nsImage: art).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            } else {
                tile.fill(ink.text.opacity(0.08)).overlay {
                    Image(systemName: "music.note").font(.system(size: 13 * k, weight: .semibold)).foregroundStyle(ink.text)
                }
            }
        }
        .clipShape(tile)
    }

    /// How far into the track, on a line `width` long along the box's bottom; moved by the minute while it plays.
    @ViewBuilder private func progress(_ track: NowPlaying.Track, width: CGFloat) -> some View {
        if let duration = track.duration, duration > 0 {
            TimelineView(.everyMinute) { context in
                // The tick's date is its minute's start, which can come before the read.
                line(track.share(at: max(context.date, Date())) ?? 0, width: width)
            }
        }
    }
    private func line(_ share: Double, width: CGFloat) -> some View {
        Capsule().fill(.black.opacity(0.35)).frame(width: width, height: 3 * k)
            .overlay(alignment: .leading) { Capsule().fill(.white).frame(width: max(3 * k, width * share), height: 3 * k) }
    }

    // MARK: Weather

    @ViewBuilder private func weather(_ face: DockAppFace, _ symbol: String?) -> some View {
        let glyph = Image(systemName: symbol ?? "cloud.sun.fill").symbolRenderingMode(symbol == nil ? .monochrome : .multicolor)
            .foregroundStyle(ink.muted)
        if box {
            VStack(spacing: 1 * k) {
                glyph.font(.system(size: 12 * k))
                value(face.value, size: 12)
            }
        } else {
            HStack(spacing: 8 * k) {
                glyph.font(.system(size: 18 * k)).frame(width: 22 * k)
                words(face, inset: false)
            }
            .padding(.horizontal, 9 * k)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Words

    /// The label over the value: centred in a box, from the left in a rectangle (its own inset unless `inset` is off).
    private func words(_ face: DockAppFace, inset: Bool = true) -> some View {
        VStack(alignment: box ? .center : .leading, spacing: 0) {
            Text(face.label.uppercased()).font(ink.mono((box ? 7 : 8.5) * k, weight: .semibold)).tracking(0.4 * k)
                .foregroundStyle(face.warn ? BarLevelInk.status(\.amber, on: nil) : ink.text2).lineLimit(1)
            value(face.value, size: box ? 12 : 14)
        }
        .padding(.horizontal, inset ? (box ? 3 : 9) * k : 0)
        .frame(maxWidth: .infinity, alignment: box ? .center : .leading)
    }

    private func value(_ text: String, size: CGFloat) -> some View {
        Text(text).font(ink.ui(size * k, .semibold)).monospacedDigit().foregroundStyle(ink.text).lineLimit(1).truncationMode(.tail)
            .minimumScaleFactor(box ? 0.7 : 0.8)
    }
}
