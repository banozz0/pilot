import AppKit
import Carbon
import PilotCore
import SwiftUI

/// Binds' parts, Keyboard, Mouse and All actions, as every page's toolbar shows its tabs (InstrumentToolbar): Binds draws
/// its own bar on Keyboard and All actions, so it draws these there; Mouse's page shows the same tabs in the frame's bar
/// (Sven, 2026-11-27: Mouse was reached only from the search).
struct BindsPartTabs: View {
    /// The tab marked: nil for Keyboard.
    let picked: AppSection?
    let go: (AppPlace) -> Void

    var body: some View {
        InstrumentSegments(options: AppPage.binds.tabs, selection: Binding(get: { picked }, set: { go(AppPlace(.binds, $0)) }))
            .fixedSize().accessibilityLabel("Binds parts")
    }
}

/// What the Keys page is measured and worded by (DrawnBinds draws it): over 1100 pt the picked key stands beside the board
/// while the board there holds every name whole, else under a board across the page.
@MainActor enum InstrumentBindsPage {
    /// The width from which the inspector may stand beside the board, and its own.
    static let beside: CGFloat = 1100, inspector: CGFloat = 272

    /// Where the inspector stands: beside the board, or under a board across the page.
    enum Arrangement { case beside, under }

    /// The arrangement on a page `width` wide and the board's keys' width in it: from 1100 pt the inspector beside the
    /// board while every name fits the narrower board there, a little smaller at most, else under it.
    static func arrangement(_ width: CGFloat, marks: InstrumentBoardFit.Marks, boards: KeyboardCaptions.Boards,
                                       style: StyleTokens) -> (Arrangement, board: CGFloat) {
        let across = width - 2 * side(width, style) - 2 * inset(width)
        guard width >= beside else { return (.under, across) }
        let narrower = across - inspector - 20
        // Beside while the narrower board holds every name, a little smaller at most; the board is drawn whole either way.
        let rooms = InstrumentBoardFit.rooms(marks, on: boards.compact, width: narrower)
        return InstrumentBoardFit.fits(rooms, measure: InstrumentBoardFit.measure(style.type.keyName), scale: InstrumentBoardFit.gentle)
            ? (.beside, narrower) : (.under, across)
    }

    /// The page's sides: the style's page margin, 16 pt on a page under 760 pt (the least window's), so the board keeps
    /// its room; the keyboard panel's inside likewise 20, or 12.
    static func side(_ width: CGFloat, _ style: StyleTokens) -> CGFloat { width < 760 ? 16 : style.density.page }
    static func inset(_ width: CGFloat) -> CGFloat { width < 760 ? 12 : 20 }

    /// How many binds each tab holds, in one pass over the binds.
    static func tabCounts(_ store: BindStore) -> [BindsKeyboard.Layer: Int] {
        var counts: [BindsKeyboard.Layer: Int] = [:]
        for key in store.binds.keys { for tab in BindsKeyboard.Layer.allCases where tab.tab.holds(key) { counts[tab, default: 0] += 1 } }
        return counts
    }

    /// A tab's name in the bar: Hyper, Shift, Ctrl, Alt, Shift Ctrl, Without Hyper.
    static func title(_ tab: BindsKeyboard.Layer) -> String {
        tab == .plain ? AppSection.plainCombos.title : tab == .hyper ? "Hyper" : String(tab.title.dropFirst(2))
    }

    /// The single modifiers' line signs, as the mockup's tabs wear them.
    static let signs: [BindsKeyboard.Layer: String] = [.shift: "shift", .ctrl: "control", .alt: "option"]

    /// The page's top and foot inset, which the pinned inspector keeps under the window's top as the page scrolls.
    static let pinInset: CGFloat = 20

    /// How far down its column the inspector rides (Moody, batch 3: beside the long table,
    /// the column under it was a dead band): at its place while its column's top (`columnTop`, in the scroll view's space) is below the page's `inset`,
    /// then held `inset` under the window's top, never past the column's foot.
    static func pin(columnTop: CGFloat, column: CGFloat, inspector: CGFloat, inset: CGFloat) -> CGFloat {
        min(max(0, inset - columnTop), max(0, column - inspector))
    }

    /// A plain combo's macOS-shadow warning (section 7: it stays on the row); nil for a Hyper bind.
    static func warning(for action: String, store: BindStore, layerKeys: [LayerKey]) -> String? {
        store.trigger(for: action).flatMap { PlainComboShadow.warning(for: $0) ?? RightControlTap.warning(for: $0, layerKeys: layerKeys) }
    }

    /// A bind's keys after Hyper's, as Instrument's big caps show them: the tab's modifiers and the key as `board`
    /// prints it; a plain combo's own modifiers and the key.
    static func capParts(_ key: Int64, action: String?, layer: BindsKeyboard.Layer, store: BindStore, board: BindsKeyboard.Board) -> [String] {
        let name = board.caption(key)
        guard layer != .plain else {
            return (action.flatMap { store.trigger(for: $0) }.map { Array($0.label.split(separator: "+").map(String.init).dropLast()) } ?? []) + [name]
        }
        return (layer.sublayer.map { $0.title.split(separator: "+").dropFirst().map(String.init) } ?? []) + [name]
    }

    static let inputSourceChanged = Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String)

    /// The key picked first: B when it is bound, as the artifact shows, else the first bound key on the board, row by row.
    static func firstPick(_ bound: [Int64: [String]], board: BindsKeyboard.Board = .init(.ansi)) -> Int64? {
        if let b = KeyNames.code(for: "B"), bound[b] != nil { return b }
        return board.spots.compactMap(\.code).first { bound[$0] != nil } ?? KeyNames.code(for: "B")
    }
}
