import AppKit
import PilotCore
import SwiftUI

/// The widget's words as the icon's accessibility value, read after the app's name, on the minute's tick the widget
/// draws on, so VoiceOver says what the widget shows.
struct DockAppWidgetWords: ViewModifier {
    let app: DockApp
    let widget: DockAppWidget?

    func body(content: Content) -> some View {
        if let widget {
            TimelineView(.everyMinute) { context in
                let face = DockAppWidgetView.face(app, widget, now: context.date)
                content.accessibilityValue("\(face.label), \(face.value)")
            }
        } else {
            content
        }
    }
}

/// What a widget beside an icon shows, as the app that reads it sends it to the Dock page's own dock.
struct DockAppSaid: Codable, Equatable {
    var face: DockAppFace
    /// Weather's sky, a symbol.
    var symbol: String?
    /// Music's: how far into the track, and its cover, small.
    var share: Double?
    var art: Data?
}

extension EnvironmentValues {
    /// Set on the Dock page's own dock: what each app's widget says, by bundle id. One that is not in it says what it does
    /// with nothing going on, and none reads anything. Nil everywhere else.
    @Entry var dockAppSaid: [String: DockAppSaid]? = nil
}

/// The widget beside an app's icon (spec dock-widgets; icon faces round 2, Sven 2026-12-19): a small box the icon's size
/// or a rectangle three icon places wide, on a tile in the ink with a hairline ring, a small capitals label over a value
/// (Q214 B), in the theme's colours. Calendar reads DockCalendar (never asking: without access, the date), Music what
/// NowPlaying hears from that app, Weather the weather extension's bar answer. Each redraws on its reader's change, and
/// the words that count down (Calendar's minutes, Music's progress line) on a minute's tick, never per frame. Its width
/// is fixed by its size, so a reading never changes the pill's width.
struct DockAppWidgetView: View {
    @Environment(\.ink) private var ink
    @Environment(\.dockAppSaid) private var said
    let app: DockApp
    let widget: DockAppWidget
    /// The fitted icon's side and the gap between icons: the widget is measured in their places (DockRow).
    let icon: CGFloat
    let gap: CGFloat
    var calendar: DockCalendar = .shared
    var player: NowPlaying = .shared
    var extensionBar: ExtensionBar = .shared
    /// Whether it holds NowPlaying's watch while it shows; a render reads a stand-in track and starts nothing.
    var watches = true

    /// Its width: its places less the last gap.
    static func width(_ size: DockAppWidgetSize, icon: CGFloat, gap: CGFloat) -> CGFloat {
        size.places == 0 ? 0 : CGFloat(size.places) * icon + CGFloat(size.places - 1) * gap
    }

    /// What `widget` beside `app` says at `now`: its words for `pilot dock`, VoiceOver and the drawing alike.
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

    private func face(at now: Date) -> DockAppFace {
        Self.face(app, widget, now: now, calendar: calendar, player: player, extensionBar: extensionBar)
    }

    /// The mockups' measures are at a 38 pt icon: each scales with the icon.
    private var k: CGFloat { icon / 38 }
    private var box: Bool { widget.size == .box }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 9 * k, style: .continuous) }

    var body: some View {
        content
            .frame(width: Self.width(widget.size, icon: icon, gap: gap), height: icon)
            .background(shape.fill(ink.text.opacity(0.09)))
            .clipShape(shape)
            .overlay(shape.strokeBorder(ink.text.opacity(0.14), lineWidth: 1))
            .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var content: some View {
        if let said { told(app.bundleID.flatMap { said[$0] }) } else {
            switch widget.kind {
            case .calendar: calendarFace
            case .music: musicFace.task(id: watches) { if watches { await player.watch() } }
            case .weather:
                let (face, symbol) = DockAppFace.weather(extensionBar.items.first { $0.id == "weather" }?.answer)
                weather(face, symbol)
            }
        }
    }

    /// Drawn from what it was told alone (the Dock page's own dock).
    @ViewBuilder private func told(_ said: DockAppSaid?) -> some View {
        switch widget.kind {
        case .calendar: words(said?.face ?? DockAppFace.calendar(nil, now: .now, size: widget.size))
        case .music:
            music(said?.face ?? DockAppFace.music(title: nil, artist: "", app: app.name), plays: said != nil, art: said?.art.flatMap(NSImage.init(data:))) { width in
                if let share = said?.share { line(share, width: width) }
            }
        case .weather: weather(said?.face ?? DockAppFace.weather(nil).face, said?.symbol)
        }
    }

    // MARK: Calendar

    private var calendarFace: some View {
        TimelineView(.everyMinute) { context in
            words(face(at: context.date))
                // Today's events again as the day turns.
                .onChange(of: Calendar.autoupdatingCurrent.startOfDay(for: context.date)) { calendar.follow(now: context.date) }
        }
    }

    // MARK: Music

    private var track: NowPlaying.Track? { player.track(in: app) }

    @ViewBuilder private var musicFace: some View {
        let track = track
        let look = music(face(at: Date()), plays: track != nil, art: track.flatMap { _ in player.art }) { width in
            if let track { progress(track, width: width) }
        }
        if box { look.accessibilityLabel(track.map { "\($0.title), \($0.artist)" } ?? "\(app.name), not playing") } else { look }
    }

    @ViewBuilder private func music(_ face: DockAppFace, plays: Bool, art: NSImage?, @ViewBuilder line: (CGFloat) -> some View) -> some View {
        if box {
            ZStack(alignment: .bottom) {
                if let art {
                    Image(nsImage: art).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "music.note").font(.system(size: 15 * k, weight: .semibold))
                        .foregroundStyle(plays ? ink.text : ink.muted).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                line(icon - 8 * k).padding(.bottom, 4 * k)
            }
        } else {
            HStack(spacing: 8 * k) {
                cover(art, plays: plays).frame(width: icon - 8 * k, height: icon - 8 * k)
                words(face, inset: false)
            }
            .padding(4 * k)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The rectangle's cover: the artwork, else a note on the ink's tile.
    private func cover(_ art: NSImage?, plays: Bool) -> some View {
        let tile = RoundedRectangle(cornerRadius: 6 * k, style: .continuous)
        return Group {
            if let art {
                Image(nsImage: art).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
            } else {
                tile.fill(ink.text.opacity(0.08)).overlay {
                    Image(systemName: "music.note").font(.system(size: 13 * k, weight: .semibold)).foregroundStyle(plays ? ink.text : ink.muted)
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
                value(symbol == nil ? "–" : face.value, size: 12)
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
            .minimumScaleFactor(box ? 0.7 : 1)
    }
}
