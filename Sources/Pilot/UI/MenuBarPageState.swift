import AppKit
import PilotCore
import SwiftUI

/// What the Menu bar page shows and changes: which bar it is set to, the item picked on it, and what a drag carries. The
/// rules are BarSettings' own; this asks them.
@MainActor @Observable
final class MenuBarPageState {
    enum Bar: Hashable { case top, menu }
    /// An item picked on one of the strips.
    struct Pick: Hashable {
        var item: BarTrayItem
        var bar: Bar
    }

    @ObservationIgnored let engine: Engine
    @ObservationIgnored let extensionBar: ExtensionBar
    @ObservationIgnored let nicknames: DisplayNicknames
    /// A render's bar; nil follows the one picked last.
    @ObservationIgnored private let fixed: BarPlacement?
    let store: BarItemsStore

    var picked: Pick?
    /// An item a search opened that is on no bar: its tile is ringed.
    var sought: BarTrayItem?
    /// A search result's key for an item, before its BarTrayItem.rawValue.
    static let itemKey = "bar.item."
    /// What the pointer is over, which shows its − as the picked one does.
    var pointed: Pick?
    /// The item being dragged, and where a drop would put it.
    private(set) var carried: BarTrayItem?
    private(set) var landing: Drop?
    /// Opens the notifications' popup at a picked bell; the page's.
    @ObservationIgnored var asksNotifications: () -> Void = {}
    /// The wallpaper under the top bar, for its tone on Glass and Clear.
    var ground: WallpaperStrip.Grid?

    init(engine: Engine, placement: BarPlacement? = nil, store: BarItemsStore = .shared, extensionBar: ExtensionBar = .shared, nicknames: DisplayNicknames = .shared) {
        (self.engine, self.store, self.extensionBar, self.nicknames, fixed) = (engine, store, extensionBar, nicknames, placement)
    }

    var settings: BarSettings { store.settings }
    var placement: BarPlacement {
        get { fixed ?? store.pagePlacement }
        set {
            guard newValue != placement else { return }
            picked = nil
            store.pagePlacement = newValue
        }
    }
    var screen: String { engine.topBar.connected.first?.name ?? "" }

    // MARK: The strips

    var strips: (top: [TopBarSide: [BarSlot]]?, menu: [BarSlot]?) { settings.preview(placement, emptyGroups: true) }
    /// The extensions' items before Pilot's own in the macOS menu bar.
    var menuExtensions: [ExtensionBar.Item] {
        extensionBar.items.filter { settings.shows(extension: $0.id, in: .menuBar, topBarOn: placement == .both) }
    }
    /// The built-in items the strips read for.
    var kinds: Set<BarKind> {
        let strips = strips
        return Set(((strips.top?.values.joined()).map(Array.init) ?? []).flatMap(\.kinds) + (strips.menu ?? []).flatMap(\.kinds))
    }

    /// Where `item` stands on the strips, the top bar before the menu bar; nil for none.
    func pick(_ item: BarTrayItem) -> Pick? {
        let strips = strips
        func holds(_ slots: [BarSlot]) -> Bool { slots.contains { $0.item == item || $0.entries.contains { $0.item == item } } }
        if let top = strips.top, top.values.contains(where: holds) { return Pick(item: item, bar: .top) }
        if let menu = strips.menu, holds(menu) { return Pick(item: item, bar: .menu) }
        if case .extension(let id) = item, strips.menu != nil, menuExtensions.contains(where: { $0.id == id }) { return Pick(item: item, bar: .menu) }
        return nil
    }

    func slots(_ bar: Bar) -> [BarSlot] { bar == .top ? strips.top.map { Array($0.values.joined()) } ?? [] : strips.menu ?? [] }

    /// The group a picked item sits in.
    func group(of pick: Pick) -> BarTrayItem? {
        slots(pick.bar).first { $0.isGroup && $0.entries.contains { $0.item == pick.item } }?.item
    }

    func name(_ item: BarTrayItem) -> String {
        switch item {
        case .extension(let id): return extensionBar.items.first { $0.id == id }?.title ?? id
        case .group(let number): return "Group \(number)"
        default: return item.drawnKind?.title ?? ""
        }
    }
    func pinned(_ item: BarTrayItem) -> Bool { item.kind?.pinned == true }
    func moves(_ pick: Pick) -> Bool {
        // macOS orders the extensions' items in its own menu bar.
        if case .extension = pick.item, pick.bar == .menu { return false }
        return !pinned(pick.item)
    }

    /// The bell draws nothing while notifications show in Pilot's dock.
    var bellInDock: Bool { NotificationSettings.shared.enabled && NotificationSettings.shared.placement == .dock }

    /// Whether the bar would draw `entry` now: a reading this Mac has not given draws nothing.
    func draws(_ entry: BarEntry) -> Bool {
        let sources = engine.barSources
        switch entry.kind {
        case .otherApps, .modes: return true
        // None while Pilot tiles nothing.
        case .workspaces: return !workspaces.isEmpty
        case .appMenus, .spacer, .divider, .group: return false
        default: return BarParts.parts(entry, sources.inputs(for: [entry]), clock: settings.clock, zone: settings.clockZone)?.isEmpty == false
        }
    }
    /// The tiler's workspaces as the bar lists them: the ones in use and the focused one.
    var workspaces: [TopBarWorkspaces.Item] {
        let tiler = engine.observers.tiler
        return TopBarWorkspaces.items(occupied: tiler.occupied.map(\.name), focused: tiler.focused, visibleHere: tiler.perMonitor.first { $0.monitorName == screen }?.workspace)
    }
    /// `kind` as it would stand in `style`.
    func entry(_ kind: BarKind, _ style: BarStyle) -> BarEntry {
        var settings = settings
        settings.set(kind, style: style)
        return settings.entry(kind)
    }

    // MARK: Changes

    /// Puts `item` last on its own side of the top bar, or last in the menu bar.
    func add(_ item: BarTrayItem) {
        let end: BarStripDrop = placement == .menuBar ? .menu(index: .max)
            : .top(item.drawnKind.map { settings.entry($0).side } ?? .right, index: .max)
        drop(item, on: end)
    }
    func drop(_ item: BarTrayItem, on target: BarStripDrop) {
        guard store.loadError == nil, store.settings.drop(item, on: target, placement: placement) else { return }
        picked = pick(item)
        if case .extension = item { extensionBar.nudge() }
    }
    func takeOff(_ item: BarTrayItem) {
        guard store.loadError == nil, store.settings.takeOff(item, placement: placement) else { return }
        settle()
        if case .extension = item { extensionBar.nudge() }
    }
    func step(_ pick: Pick, by: Int) {
        store.settings.step(pick.item, by: by, inTopBar: pick.bar == .top, topBarOn: placement == .both)
    }
    /// Takes `item` out of its group, or splits `group`.
    func ungroup(_ item: BarTrayItem?, group: BarTrayItem? = nil) {
        store.settings.ungroup(item, group: group?.groupNumber)
        settle()
    }
    /// A change may have taken the picked item off the bar.
    func settle() {
        pointed = nil
        if let picked { self.picked = pick(picked.item) }
    }

    /// What the bar's own right click says on groups, for an item of the top bar: put it in one, or take it out.
    func groupRows(_ pick: Pick) -> [(title: String, run: () -> Void)] {
        if pick.item.drawnKind == .group { return [("Ungroup", { [weak self] in self?.ungroup(nil, group: pick.item) })] }
        guard pick.bar == .top else { return [] }
        var rows = settings.groupRows(pick.item, names: engine.barSources.itemName).compactMap { row -> (title: String, run: () -> Void)? in
            guard case .action(let title, .edit(let edit), _, _) = row else { return nil }
            return (title, { [weak self] in self?.store.settings.apply(edit, on: pick.item); self?.settle() })
        }
        if let group = group(of: pick) { rows.append(("Ungroup", { [weak self] in self?.ungroup(nil, group: group) })) }
        return rows
    }

    func reset(_ reset: BarReset) {
        switch reset {
        case .clear: store.settings.clearAll(in: placement, extensions: extensionBar.items.map(\.id))
        case .restore: store.settings.restoreDefaultItems(in: placement)
        }
        settle()
        extensionBar.nudge()
    }

    /// The preset already on stays as it is: chosen again it would put its sizes back, which only Reset sizes does.
    func choose(_ preset: BarPreset) throws {
        if settings.shape != preset { try store.choosePreset(preset.name) }
    }

    // MARK: A drag

    /// `item` is in hand. The picked item's card goes, but a group's stays for an item it can take: its Drop here takes one.
    func lift(_ item: BarTrayItem) {
        if picked?.item.drawnKind != .group || !BarSettings.groupable(item) { picked = nil }
        carry(item)
    }
    func carry(_ item: BarTrayItem?, _ drop: Drop? = nil) {
        if carried != item { carried = item }
        if landing != drop { landing = drop }
    }
    struct Drop: Equatable {
        var target: BarStripDrop
        /// Its line along the bar.
        var caret: CGFloat = 0
    }

    /// Where a drop of `item` at `at` lands on the top bar; nil off it.
    static func topDrop(_ drop: BarDrop, _ item: BarTrayItem, at: CGPoint) -> Drop? {
        if let number = drop.group(x: at.x, y: at.y, dragging: item) { return Drop(target: .group(number)) }
        return drop.target(x: at.x, y: at.y, dragging: item).map { Drop(target: .top($0.side, index: $0.index), caret: $0.caret) }
    }
    /// The same on the menu bar: before the slot under the pointer; never an item of the top bar alone.
    static func menuDrop(_ slots: [BarDrop.Slot], _ item: BarTrayItem, x: CGFloat) -> Drop? {
        if item.topBarOnly { return nil }
        if let number = BarDrop.group(x: x, slots: slots, dragging: item) { return Drop(target: .group(number)) }
        let at = BarDrop.menuTarget(x: x, slots: slots, dragging: item)
        return Drop(target: .menu(index: at.index), caret: at.caret)
    }
}

/// The page's two resets, each asked first.
enum BarReset {
    case clear, restore

    /// The bar `placement` names in a sentence.
    private static func bars(_ placement: BarPlacement) -> String {
        switch placement {
        case .menuBar: "the macOS menu bar"
        case .topBar: "Pilot's top bar"
        case .both: "Pilot's top bar and the macOS menu bar"
        }
    }
    func question(_ placement: BarPlacement) -> String {
        let bar = placement == .both ? "both bars" : placement == .menuBar ? "the menu bar" : "the top bar"
        return self == .clear ? "Clear every item from \(bar)?" : "Restore the default items in \(bar)?"
    }
    var button: String { self == .clear ? "Clear all" : "Restore defaults" }
    func message(_ placement: BarPlacement) -> String {
        let other = placement == .both ? "" : placement == .menuBar ? " Items that are also in the top bar stay there." : " Items that are also in the menu bar stay there."
        return self == .clear
            ? "This takes every item off \(Self.bars(placement)), also the ones from extensions.\(other) Pilot's own icon stays, so you can still open Pilot. Restore defaults brings the default items back."
            : placement == .both
                ? "The items, their order and their places go back to Pilot's defaults. The clock's pattern and the bar's colour stay."
                : "Pilot's default items come back to \(Self.bars(placement)).\(other) The clock's pattern and the bar's colour stay."
    }
}
