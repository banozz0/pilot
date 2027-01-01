import AppKit
import PilotCore
import SwiftUI

/// What Desktop › Cursor asks for and shows on its own.
@MainActor @Observable
final class CursorPageState {
    /// The shape waiting on the Accessibility offer.
    var offered: CursorSetID?
    var customising = false
    /// The shapes whose big pictures are read: until then Large and Huge show the small ones, drawn bigger.
    var sharp: Set<CursorSetID> = []
    @ObservationIgnored let samples = CursorSamples()

    func sharpen(_ shape: CursorSetID) {
        guard !sharp.contains(shape) else { return }
        samples.read(shape, scale: 5) { [weak self] in self?.sharp.insert(shape) }
    }
}

/// Desktop › Cursor (P84, spec §6; a page of its own since Sven, 2026-12-29, Q868; drawn since his pick of 2027-01-01, Q918):
/// a desktop to try the cursor on, and beside it Pilot drawing it in place of macOS's, in a shape, a size and colours, over
/// its effects, which draw whether or not Pilot draws the cursor. While Accessibility's own pointer colours are on, turning
/// it on or a new shape first offers Reset Colors there, or the set would revert outside the front window.
struct CursorPage: View {
    @Environment(\.landingRing) private var ringed
    let look: Look
    let cursors: CursorSets
    let effects: CursorEffects
    @State private var state = CursorPageState()

    /// The light window the samples sit on, and the ground the weak-pair check was drawn for (the designer's).
    static let lightGround: UInt32 = 0xEEF1F5
    static let darkGround: UInt32 = 0x14161C

    /// The shared look's stores, or in-memory ones for a render's own look.
    init(look: Look = .shared, cursors: CursorSets? = nil, effects: CursorEffects? = nil) {
        self.look = look
        self.cursors = cursors ?? .of(look)
        self.effects = effects ?? .of(look)
    }

    var body: some View {
        DrawnCursorHost(look: look, cursors: cursors, effects: effects, state: state, ringed: ringed)
            .sheet(isPresented: $state.customising) { CursorColoursPopup(look: look, cursors: cursors, samples: state.samples).pilotSheet() }
    }
}

/// Custom's fill and outline, on a light window and a dark one, and the pair's contrast.
struct CursorColoursPopup: View {
    @Environment(\.ink) private var ink
    let look: Look
    let cursors: CursorSets
    let samples: CursorSamples

    var body: some View {
        let (fill, outline) = pair, ratio = Contrast.ratio(fill, outline), weak = ratio < CursorCustom.weakRatio
        SettingsPopup(title: "Custom colours", size: CGSize(width: 560, height: 330)) { EmptyView() } content: {
            VStack(spacing: 16) {
                HStack(spacing: 0) {
                    ForEach([CursorPage.lightGround, CursorPage.darkGround], id: \.self) { ground in
                        HStack { ForEach(CursorSamples.shown, id: \.self) { name in picture(name).frame(maxWidth: .infinity) } }
                            .padding(.horizontal, 10).frame(maxHeight: .infinity).background(Color(hex: ground))
                    }
                }
                .frame(height: 158).clipShape(.rect(cornerRadius: 10))
                .accessibilityElement().accessibilityLabel("\(cursors.shape.title) cursor in your colours")
                HStack(spacing: 12) {
                    well("Fill", fill) { cursors.fill = .custom($0) }.frame(maxWidth: .infinity, alignment: .leading)
                    Button { (cursors.fill, cursors.outline) = (.custom(outline), .custom(fill)) } label: { Image(systemName: "arrow.left.arrow.right") }
                        .buttonStyle(.pilot).help("Swap fill and outline").accessibilityLabel("Swap fill and outline")
                    well("Outline", outline) { cursors.outline = .custom($0) }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .disabled(!cursors.drawn || cursors.working)
            }
        } foot: {
            Text("Fill and outline \(String(format: "%.1f", ratio)):1. " + (weak ? "Below 2:1, the cursor can be hard to see on some windows. Pilot still uses your colours." : "It is easy to see on light and dark windows."))
                .foregroundStyle(weak ? ink.yellow : ink.muted).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func picture(_ name: String) -> some View {
        let palette = samples.palette(cursors.shape, .custom, theme: look.themeID, custom: cursors.custom(cursors.shape), resolved: look.packAppearance)
        if let image = samples.art(cursors.shape, name, palette: palette, scale: cursors.shape == .classic ? 1 : 1.5, side: 64) { Image(nsImage: image) }
    }

    /// Custom's fill and outline on the shape: each picked one, or the theme's.
    private var pair: (fill: UInt32, outline: UInt32) {
        let custom = cursors.custom(cursors.shape)
        return custom.colours(samples.palette(cursors.shape, .theme, theme: look.themeID, custom: custom, resolved: look.packAppearance))
    }

    private func well(_ name: String, _ rgb: UInt32, set: @escaping (UInt32) -> Void) -> some View {
        HStack(spacing: 10) {
            CursorWell(name: name, rgb: rgb, set: set)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(ink.ui(12)).foregroundStyle(ink.text2)
                Text(ColourAnswer.hex(rgb)).font(ink.mono(12)).foregroundStyle(ink.text)
            }
            .fixedSize()
        }
    }
}

/// A colour well whose panel closes as the page's other wells do (`ColourPanelCloser`).
struct CursorWell: View {
    let name: String, rgb: UInt32
    let set: (UInt32) -> Void

    var body: some View {
        ColorPicker(name, selection: Binding(get: { Color(hex: rgb) }, set: { set($0.rgb) }), supportsOpacity: false)
            .labelsHidden()
            .onAppear { ColourPanelCloser.shared.wellAppeared() }
            .onHover { if $0 { ColourPanelCloser.shared.pointerOnWell() } }
            .onDisappear { ColourPanelCloser.shared.wellDisappeared() }
    }
}

/// The cursor as it looks in use, its trail and halos with it, for the page's pictures. Pure.
enum CursorPreview {
    /// A cursor's first frame, its hotspot from its top left and its size, in points: the shapes' 32 pt canvas.
    struct Picture { let image: CGImage; let hotspot: CGPoint; var size = CGSize(width: 32, height: 32) }

    /// macOS's own arrow and hand, as AppKit has them.
    @MainActor static let macOS: [String: Picture] = {
        let cursors: [(String, NSCursor)] = [("arrow", .arrow), ("pointing-hand", .pointingHand)]
        return Dictionary(uniqueKeysWithValues: cursors.compactMap { name, cursor in
            var rect = CGRect(origin: .zero, size: cursor.image.size)
            return cursor.image.cgImage(forProposedRect: &rect, context: nil, hints: nil).map {
                (name, Picture(image: $0, hotspot: cursor.hotSpot, size: cursor.image.size))
            }
        })
    }()

    /// The arrow at the end of a wave across `size`, or in its middle with `still`, `scale` times its size, drawn at 2x.
    static func image(_ arrow: Picture?, scale: CGFloat = 1, pixelated: Bool = false, trail: CursorTrail = .off, ring: Bool = false, ripple: Bool = false,
                      effect: CursorEffectColours, size: CGSize, still: Bool) -> NSImage? {
        let s: CGFloat = 2, (w, h) = (size.width, size.height)
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: Int(w * s), height: Int(h * s), bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.scaleBy(x: s, y: s)
        // y counts up, as the painter draws.
        func wave(_ t: CGFloat) -> CGPoint {
            let u = 1 - t, (a, b, c, d) = (u * u * u, 3 * u * u * t, 3 * u * t * t, t * t * t)
            return CGPoint(x: w * (0.06 * a + 0.28 * b + 0.56 * c + 0.84 * d), y: h * (0.24 * a + 1.06 * b + 0.02 * c + 0.78 * d))
        }
        var state = CursorEffectState()
        (state.trail, state.ring, state.ripple, state.ringScale) = (trail, ring, ripple, scale)
        state.pointer = still ? CGPoint(x: w / 2 - 4, y: h / 2 + 5) : wave(1)
        let n = trail == .dots ? 9 : 41
        state.samples = still || trail == .off ? [] : (0..<n).map { i in
            let t = CGFloat(i) / CGFloat(n - 1)
            return .init(point: wave(t), time: 1 - trail.length * (1 - Double(t)))
        }
        state.ringFade.go(1, 0, instant: true)
        if ripple { state.ripples = [.init(point: state.pointer, time: 1 - 0.15, right: false)] }
        CursorEffectPainter.draw(state, effect, now: 1, in: ctx)
        ctx.interpolationQuality = pixelated ? .none : .high
        if let arrow {
            let (pw, ph) = (arrow.size.width * scale, arrow.size.height * scale), at = state.pointer
            // The hotspot is from the picture's top left; the context counts up from the bottom.
            ctx.draw(arrow.image, in: CGRect(x: at.x - arrow.hotspot.x * scale, y: at.y - ph + arrow.hotspot.y * scale, width: pw, height: ph))
        }
        return ctx.makeImage().map { NSImage(cgImage: $0, size: size) }
    }
}
