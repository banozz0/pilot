import AppKit
import PilotCore
import SwiftUI

/// Beside the Canvases branch's list, the chosen canvas large (spec canvas, decision 13; SuperCmd's browse view, ideas
/// only): its title, its picture in an inset well, when it was edited, its style and marks, and Open ↵ at the foot. On
/// New canvas, an empty page in the style kept for new canvases and Create ↵. Read off the main thread each time the
/// chosen row changes, as FilePreviewPane reads a file; any menu layout hosts it through LinePreviewSlot.
struct CanvasPreviewPane: View {
    @Environment(\.style) private var style
    let row: MenuEntry?
    /// What Return does, as the footer says it ("Open", "Run").
    var enter = "Open"

    @State private var shown: Shown?

    /// The pane's width in the menu: the list keeps the rest, about 40% of Hub's 750 (SuperCmd's 40 to 60).
    static let width: CGFloat = 430
    /// The well's height; the picture fits inside it.
    static let wellHeight: CGFloat = 200

    /// What the pane draws for one row.
    struct Shown {
        var title: String
        var facts: [String]
        var picture: NSImage?
        /// New canvas: its page's ground, drawn empty.
        var fresh: UInt32?
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let shown {
                // The page title's face, larger: the canvas's name heads the pane (SuperCmd's big title).
                Text(shown.title).font(style.font(\.pageTitle, size: 22)).foregroundStyle(style.color(\.text)).lineLimit(1).truncationMode(.tail)
                    .accessibilityAddTraits(.isHeader)
                well(shown)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(shown.facts.enumerated()), id: \.offset) { n, fact in
                        Text(fact).styleText(n == 0 ? \.body : \.caption).foregroundStyle(style.color(n == 0 ? \.text2 : \.text3)).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                HStack {
                    Spacer()
                    // The footer's Return again where the eye is, as a pill (SuperCmd's Add to Library); the footer says it
                    // to VoiceOver.
                    HStack(spacing: 8) {
                        Text(enter).styleText(\.strong).foregroundStyle(style.color(\.text))
                        InstrumentKey(text: "↵")
                    }
                    .fixedSize()
                    .padding(.leading, 14).padding(.trailing, 7).padding(.vertical, 6)
                    .background {
                        RoundedRectangle(cornerRadius: style.radii.control + 4, style: .continuous).fill(style.color(\.well))
                            .strokeBorder(style.color(\.line2), lineWidth: 1)
                    }
                    .accessibilityHidden(true)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: row?.target) { await load(row) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(shown.map { "Preview of \($0.title)" } ?? "No preview")
    }

    /// The picture fitted inside an inset well with a hairline; New canvas a dashed page with a plus on its ground.
    @ViewBuilder private func well(_ shown: Shown) -> some View {
        let shape = RoundedRectangle(cornerRadius: style.radii.card, style: .continuous)
        ZStack {
            if let ground = shown.fresh {
                let page = Color(rgb: ground)
                RoundedRectangle(cornerRadius: style.radii.control, style: .continuous).fill(page)
                    .overlay {
                        RoundedRectangle(cornerRadius: style.radii.control, style: .continuous)
                            .strokeBorder(style.color(\.line2), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                    }
                    .overlay {
                        Image(systemName: "plus").font(.system(size: 30, weight: .light))
                            .foregroundStyle(ground.isLight ? Color.black.opacity(0.45) : Color.white.opacity(0.55))
                    }
                    .padding(22)
            } else if let picture = shown.picture {
                Image(nsImage: picture).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: style.radii.control, style: .continuous))
                    .padding(14)
            } else {
                Image(systemName: "scribble.variable").font(.system(size: 34, weight: .light)).foregroundStyle(style.color(\.text3))
            }
        }
        .frame(maxWidth: .infinity).frame(height: Self.wellHeight)
        .background(style.color(\.well), in: shape)
        .overlay { shape.strokeBorder(style.color(\.line), lineWidth: 1) }
    }

    /// Arrowing through rows reads only where the selection rests: a short wait, cancelled by the next row.
    private func load(_ row: MenuEntry?) async {
        guard let row else { return shown = nil }
        if case .action(CanvasLauncher.newID) = row.target {
            let kept = await Task.detached(priority: .userInitiated) { CanvasStore().keptStyle() }.value
            shown = Shown(title: "New canvas", facts: ["A page with no edge, saved as you draw", "\(Self.describe(kept)), the style kept for new canvases"],
                          fresh: kept.ground)
            return
        }
        guard case .canvas(let id) = row.target else { return shown = nil }
        try? await Task.sleep(for: .milliseconds(40))
        guard !Task.isCancelled else { return }
        let pinned = CanvasPins.shared.has(id)
        let read = await Task.detached(priority: .userInitiated) { Self.read(id, pinned: pinned) }.value
        guard !Task.isCancelled else { return }
        shown = read.map { Shown(title: $0.title, facts: $0.facts, picture: $0.picture.map { NSImage(cgImage: $0.value, size: .zero) }) }
    }

    /// One canvas's title, facts and picture, read from its file and its `.previews` picture.
    nonisolated private static func read(_ id: String, pinned: Bool) -> (title: String, facts: [String], picture: Unchecked<CGImage>?)? {
        let store = CanvasStore()
        guard let entry = try? store.find(id) else { return nil }
        let image = CGImageSourceCreateWithURL(store.preview(id) as CFURL, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        let edited = "Edited \(entry.edited.formatted(.relative(presentation: .named))) · \(entry.edited.formatted(.dateTime.day().month(.abbreviated).year()))"
        if let problem = entry.problem { return (entry.title, [edited, problem], image.map(Unchecked.init)) }
        let file = try? store.load(entry.url)
        var second = [file.map { describe($0.style) }, entry.marks == 1 ? "1 mark" : "\(entry.marks) marks"].compactMap(\.self)
        if pinned { second.insert("Pinned", at: 0) }
        return (entry.title, [edited, second.joined(separator: " · ")], image.map(Unchecked.init))
    }

    /// A style in a few words: its look, and a Custom page's pattern.
    nonisolated static func describe(_ style: CanvasStyle) -> String {
        style.look == .custom && style.pattern != .none ? "\(style.look.name), \(style.pattern.name.lowercased())" : style.look.name
    }
}

/// A row of the Canvases branch beside its preview (spec canvas, decision 13; SuperCmd's browse rows, ideas only): the
/// canvas's picture on a 44 pt tile, its title over when it was edited, no kind at the right. New canvas wears a dashed
/// tile with a plus.
struct CanvasMenuRow: View {
    @Environment(\.style) private var style
    let row: MenuEntry
    let on: Bool
    let query: String

    static let height: CGFloat = 58
    static let tile: CGFloat = 44

    var body: some View {
        HStack(spacing: 12) {
            tile
            VStack(alignment: .leading, spacing: 2) {
                Text(InstrumentMenuRow.marked(row.shownTitle, query, line: style.color(\.text3))).styleText(\.row)
                    .foregroundStyle(style.color(\.text))
                if let detail = row.detail { Text(detail).styleText(\.caption).foregroundStyle(style.color(\.text3)) }
            }
            .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, minHeight: Self.height, maxHeight: Self.height, alignment: .leading)
        .instrumentPicked(on)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    @ViewBuilder private var tile: some View {
        let shape = RoundedRectangle(cornerRadius: style.radii.control, style: .continuous)
        Group {
            if case .canvas = row.target, case .icon(let picture, _)? = row.art(tiled: true) {
                Image(nsImage: picture).resizable().interpolation(.high).aspectRatio(contentMode: .fit).padding(3)
            } else if case .canvas = row.target {
                Image(systemName: "scribble.variable").foregroundStyle(style.color(\.text3))
            } else {
                Image(systemName: "plus").font(.system(size: 16, weight: .regular)).foregroundStyle(style.color(on ? \.text : \.text2))
            }
        }
        .frame(width: Self.tile, height: Self.tile)
        .background(style.color(\.well), in: shape)
        .overlay {
            if case .canvas = row.target {
                shape.strokeBorder(style.color(\.line), lineWidth: 1)
            } else {
                shape.strokeBorder(style.color(\.line2), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
        }
        .accessibilityHidden(true)
    }
}

private extension UInt32 {
    /// A page light enough for dark ink.
    var isLight: Bool {
        let r = Double((self >> 16) & 0xFF), g = Double((self >> 8) & 0xFF), b = Double(self & 0xFF)
        return (0.299 * r + 0.587 * g + 0.114 * b) / 255 > 0.6
    }
}
