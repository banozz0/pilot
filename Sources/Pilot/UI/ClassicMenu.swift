import AppKit
import PilotCore
import SwiftUI

/// What Line draws as Classic did (menu Rail and Classic T8; Classic Shell since Q139, Line's root since Q165): the root as a
/// terminal pane's list, JetBrains Mono in every role, rule headings and a cursorline. Line is the one Instrument menu.
enum ClassicMenu {
    /// `tokens` with every role in JetBrains Mono (notes › Classic: Face), regular with keys and titles a weight up: the search
    /// at 18, a row at 16 (the root's) or 15, meta at 12.5; headings in lowercase, as Omarchy's. The sizes are as drawn: the mockups' are already a step up. Line
    /// icons stay the system's symbols.
    static func face(_ tokens: StyleTokens) -> StyleTokens {
        func mono(_ size: Double, _ weight: Int = 400, tracking: Double = 0) -> TypeRole {
            TypeRole(face: .bundled(StyleTokens.jetBrainsMono(weight)), size: size, tracking: tracking)
        }
        var type = tokens.type
        type.body = mono(13.5)
        type.strong = mono(13.5, 600)
        type.caption = mono(12.5)
        type.small = mono(11.5)
        type.title = mono(14, 600)
        type.pageTitle = mono(16, 600)
        type.display = mono(type.display.size, 500)
        type.mono = mono(12.5)
        type.eyebrow = mono(12.5)
        type.key = mono(11.5, 500)
        type.search = mono(18)
        type.row = mono(15, 500)
        type.keyName = mono(11.5, 500)
        type.barLabel = mono(11, 500)
        type.barStrong = mono(12.5, 600)
        type.barTime = mono(12.5, 500)
        return tokens.retyped(type)
    }

    /// The root's row face: 16 pt, a step over a list's.
    static let rootRow: Double = 16
    /// How far under its middle a heading stands, nearer the rows it names.
    static let headingDrop: CGFloat = 3
}

// MARK: - Kinds

/// The kinds Tab steps through, as Classic's status line and Line's foot count them.
enum ClassicKinds {
    /// A kind's count (Menu.count(of:)): All's is what the typed search found; blank where the navigator counts nothing
    /// (files under All, files and packages before a search).
    @MainActor static func count(of kind: MenuEntry.Kind?, _ model: MenuModel) -> String? {
        guard let kind else {
            guard !model.nav.query.isEmpty else { return nil }
            return String(model.nav.rows.count { !$0.isOffer })
        }
        return model.nav.count(of: kind).map(String.init)
    }

    /// A kind at zero: the third text where it reads at 4.5:1 on the panel, else the second.
    static func quiet(_ style: StyleTokens) -> KeyPath<StyleColors, Paint> {
        Contrast.ratio(style.colors.text3.rgb, style.colors.panel.rgb) >= 4.5 ? \.text3 : \.text2
    }
}

// MARK: - Root

/// The root (frame D1): under `── go to`, the root's rows, the navigator's own, so the arrows, Return and → walk them;
/// no recents over them (Sven 2026-10-20: a simple menu). Favourites, where there are any, lead under a heading of their
/// own with their ⌘ numbers (launcher-best T13). Update and Clean say what waits in them. Line draws it at its 36 pt rows
/// (`row`).
struct ClassicRoot: View {
    @Bindable var model: MenuModel
    let pointer: PointerTrack
    var row: CGFloat = MenuPanelSize.classicRow

    var body: some View {
        let nav = model.nav, pointing = model.pointedRows(pointer), headings = nav.homeHeadings
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if headings.isEmpty { ClassicHeading(title: "go to") }
                    ForEach(Array(nav.rows.enumerated()), id: \.element.id) { index, entry in
                        // One view per row with its heading, so scrolling to a row brings its heading too.
                        VStack(spacing: 0) {
                            if let heading = headings[index] { ClassicHeading(title: heading.title(goTo: true)) }
                            ClassicRootRow(row: entry, on: index == nav.selection, right: model.waitingNote(entry), number: nav.number(at: index), height: row)
                                .pointerRow(pointing, index)
                        }
                        .id(entry.id)
                    }
                }
                .padding(.vertical, 6)
            }
            .scrollIndicators(.never)
            .fadesAtEdges()
            .scrollsToSelection(pointing) { Cut.near(proxy, from: $0, to: $1, in: nav.rows.map(\.id)) }
        }
        .allowsHitTesting(nav.actions == nil)
    }
}

/// A root row, 38 pt (Line's 36): its icon or glyph, its name at 16 pt, at its right what waits in it (`right`) and a
/// favourite's ⌘ number, quiet; current, the cursorline with its glyph in the accent.
private struct ClassicRootRow: View {
    @Environment(\.style) private var style
    let row: MenuEntry
    let on: Bool
    let right: String?
    let number: Int?
    var height: CGFloat = MenuPanelSize.classicRow

    var body: some View {
        HStack(spacing: 12) {
            ClassicIcon(row: row, on: on)
            Text(row.shownTitle).font(style.font(\.row, size: ClassicMenu.rootRow / style.scale)).foregroundStyle(style.color(\.text))
            Spacer(minLength: 8)
            if let right {
                Text(right).styleText(\.caption).foregroundStyle(style.color(\.text3))
            }
            if let number { CommandNumber(number: number) }
        }
        .lineLimit(1)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
        .cursorline(on)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A heading: its name in lowercase, in the quiet colour (Classic Shell, Q139). With Increase contrast on a rule runs
/// through it, `── windows ─────────` (BarEdge).
private struct ClassicHeading: View {
    @Environment(\.style) private var style
    let title: String

    var body: some View {
        HStack(spacing: 8) {
            if BarEdge.lined { Rectangle().fill(style.color(\.line2)).frame(width: 12, height: 1) }
            Text(title.lowercased()).styleText(\.caption).foregroundStyle(style.color(\.text3)).lineLimit(1).fixedSize()
            if BarEdge.lined { Rectangle().fill(style.color(\.line)).frame(height: 1) } else { Spacer(minLength: 0) }
        }
        .padding(.horizontal, 20)
        .offset(y: BarEdge.lined ? 0 : ClassicMenu.headingDrop)
        .frame(maxWidth: .infinity, minHeight: MenuPanelSize.classicRootHeading, maxHeight: MenuPanelSize.classicRootHeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityAddTraits(.isHeader)
    }
}

extension View {
    /// Classic's current row: a flat band edge to edge in the raised colour with a 3 pt accent bar in the gutter, no corner,
    /// no inset: a terminal's current line, not a launcher's pill (Q139).
    func cursorline(_ on: Bool) -> some View { modifier(ClassicCursorline(on: on)) }
}

private struct ClassicCursorline: ViewModifier {
    @Environment(\.style) private var style
    let on: Bool

    func body(content: Content) -> some View {
        content
            .background(on ? style.color(\.raised) : .clear)
            .overlay(alignment: .leading) { if on { Rectangle().fill(style.color(\.accent)).frame(width: 3) } }
    }
}

/// A row's icon: an app's own, a window's tile, an emoji, or its line glyph in the accent while it is current.
private struct ClassicIcon: View {
    @Environment(\.style) private var style
    let row: MenuEntry
    let on: Bool
    var tile: CGRect?

    var body: some View {
        if case .branch(let branch) = row.target, row.icon == nil {
            Image(systemName: InstrumentRowIcon.glyph(of: branch)).font(style.font(\.icon))
                .foregroundStyle(style.color(on ? \.accentText : \.text2))
                .frame(width: 22, height: 22).accessibilityHidden(true)
        } else {
            InstrumentRowIcon(row: row, on: on, tile: tile)
        }
    }
}
