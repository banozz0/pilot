import AppKit
import PilotCore
import SwiftUI

// What the pages that show a screen share (Voice, Tiling): Pilot's top bar and a window, made up, in the look in use.

/// Pilot's top bar on a page's screen, with what the page puts in it.
struct SampleBar<Item: View>: View {
    enum Side { case left, centre, right }

    @Environment(\.style) private var style
    let width: CGFloat
    /// The wallpaper under it, for its words' colour.
    var ground: WallpaperStrip.Grid?
    var app = "Notes"
    var side = Side.left
    @ViewBuilder let item: Item
    static var height: CGFloat { 30 }

    var body: some View {
        let (ink, tone) = TopBarColour.ink(.theme, style: style, background: .clear, wallpaper: ground, look: .shared)
        HStack(spacing: 14) {
            HStack(spacing: 14) {
                InstrumentMark()
                if side == .left { item }
                HStack(spacing: 4) {
                    ForEach(1..<4) { n in
                        Text("\(n)").foregroundStyle(ink.color(n == 2 ? \.onAccent : \.text)).frame(width: 22, height: 20)
                            .background { if n == 2 { RoundedRectangle(cornerRadius: 5).fill(ink.color(\.accent)) } }
                    }
                }
                // As much of the app's menus as there is room for before the clock.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { name; ForEach(["File", "Edit", "View"], id: \.self) { Text($0) } }
                    name
                    Color.clear.frame(width: 0, height: 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 12) {
                Text(Self.clock)
                if side == .centre { item }
            }
            .fixedSize()
            HStack(spacing: 14) {
                if side == .right { item }
                ForEach(["wifi", "speaker.wave.2", "power"], id: \.self) { Image(systemName: $0) }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .styleText(\.body).lineLimit(1)
        .foregroundStyle(ink.color(\.text)).inked(ink)
        .padding(.horizontal, 14).frame(width: width, height: Self.height)
        .background { TopBarColour.toneGround(tone, background: .clear) }
    }

    private var name: some View { Text(app).fontWeight(.semibold) }
    /// A Friday evening, written the way this Mac writes one.
    private static var clock: String {
        (DateComponents(calendar: .current, year: 2027, month: 1, day: 1, hour: 22, minute: 18).date ?? .now).formatted(.dateTime.weekday().day().month().hour().minute())
    }
}

/// A window on a page's screen: its three buttons, its app's name, and what is in it.
struct SampleWindow<Inside: View>: View {
    @Environment(\.style) private var style
    let app: String
    let size: CGSize
    /// Its edge, where it is the one in front.
    var border: (width: CGFloat, colour: Color)?
    @ViewBuilder let inside: Inside
    static var head: CGFloat { 42 }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(spacing: 0) {
            ZStack {
                style.color(\.sidebar)
                Text(app).styleText(\.strong)
                HStack(spacing: 8) {
                    ForEach([0xFF5F57, 0xFEBC2E, 0x28C840] as [UInt32], id: \.self) { Circle().fill(Color(Paint($0))).frame(width: 12, height: 12) }
                    Spacer()
                }
                .padding(.leading, 14)
            }
            .frame(height: Self.head)
            inside.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).clipped()
        }
        .lineLimit(1)
        .foregroundStyle(style.color(\.text))
        .background(style.color(\.canvas))
        .frame(width: size.width, height: size.height)
        .clipShape(shape)
        .overlay { shape.strokeBorder(border?.colour ?? style.color(\.line2), lineWidth: border?.width ?? 1) }
        .shadow(color: .black.opacity(0.28), radius: 18, y: 10)
    }
}

extension DrawnSheet {
    /// `rect` with its two lower corners round: the hole in a card whose foot is a screen.
    static func footed(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY), radius: radius)
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.minY), radius: radius)
        path.closeSubpath()
        return path
    }
}
