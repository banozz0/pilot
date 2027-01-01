import CoreGraphics
import PilotCore

/// Something in the dock that can be picked, moved and taken out: an app or a divider by its key, or a widget.
enum DockItem: Hashable {
    case app(String)
    case widget(DockSlot)
}

/// What a drag on the Dock page carries: something in the dock, or something of the tray under it.
enum DockCarried: Equatable {
    case item(DockItem), pin(DockPin), divider, widget(DockSlot)

    var isWidget: Bool {
        switch self {
        case .widget, .item(.widget): true
        default: false
        }
    }
    /// What in the dock it is, for leaving it out of the places to land between.
    var item: DockItem? { if case .item(let item) = self { item } else { nil } }
}

/// Where it lands: a place among the other apps, a side and a place among that side's other widgets, or out of the dock.
enum DockDrop: Equatable {
    case app(Int), widget(TopBarSide, Int), out
}

/// The dock as it stood when a drag began, in the stage's space: where a point lands never depends on what the drag moved.
struct DockGround {
    var apps: [(key: String, frame: CGRect)] = []
    var widgets: [(slot: DockSlot, side: TopBarSide, frame: CGRect)] = []
    var pill = CGRect.zero

    /// How far over or under the dock still counts as on it.
    static let reach: CGFloat = 26

    func drop(_ carried: DockCarried, at point: CGPoint) -> DockDrop {
        guard point.y > pill.minY - Self.reach, point.y < pill.maxY + Self.reach else { return .out }
        guard carried.isWidget else {
            return .app(apps.filter { carried.item != .app($0.key) && $0.frame.midX < point.x }.count)
        }
        let middle = ((apps.first?.frame.minX ?? pill.midX) + (apps.last?.frame.maxX ?? pill.midX)) / 2
        let side: TopBarSide = point.x < middle ? .left : .right
        return .widget(side, widgets.filter { $0.side == side && carried.item != .widget($0.slot) && $0.frame.midX < point.x }.count)
    }
}

/// The edits the Dock page makes to one dock, the same for a drag, a key, a press and VoiceOver: on a copy of the
/// settings, so a drag can show the dock as a drop would leave it.
@MainActor
struct DockEditing {
    var settings: DockSettings
    /// The dock edited; nil is All.
    let id: String?
    /// The macOS Dock's own pins.
    let pins: [DockPin]

    var shown: DockSettings { settings.showing(id) }

    /// The apps and dividers the dock keeps, in their order, Finder first.
    var apps: [DockApp] { DockController.apps(shown, pins: shown.pinned(pins), running: [], byApp: [:], front: nil) }

    /// Everything in the dock, left to right.
    var items: [DockItem] {
        let shown = shown
        return shown.widgets(on: .left).map(DockItem.widget) + apps.map { .app($0.key) } + shown.widgets(on: .right).map(DockItem.widget)
    }

    /// Lands `carried` at `drop`; what it is in the dock now, nil once out of it. Put back where it was it changes nothing: a
    /// save would give a named dock that shows All's widgets a list of its own.
    @discardableResult
    mutating func land(_ carried: DockCarried, _ drop: DockDrop) -> DockItem? {
        var now = self
        let item = now.put(carried, drop)
        if now.items != items { self = now }
        return item
    }

    private mutating func put(_ carried: DockCarried, _ drop: DockDrop) -> DockItem? {
        switch (carried, drop) {
        case (.item(let item), .out):
            takeOut(item)
            return nil
        case (.item(.app(let key)), .app(let index)):
            move(key, to: index)
            return .app(key)
        case (.pin(let pin), .app(let index)):
            let pins = pins
            settings.on(id) { $0.keep(pin, dock: pins) }
            move(pin.key, to: index)
            return .app(pin.key)
        case (.divider, .app(let index)):
            let apps = apps
            let key = settings.on(id) { $0.addDivider(after: nil, among: apps) }
            move(key, to: index)
            return .app(key)
        case (.widget(let slot), .widget(let side, let index)), (.item(.widget(let slot)), .widget(let side, let index)):
            settings.on(id) {
                if !$0.widgets.contains(slot) { try? $0.add(slot) }
                $0.place(slot, on: side, at: index)
            }
            return .widget(slot)
        default:
            return nil
        }
    }

    /// A press on `carried` in the tray: last among the apps, or last on the right.
    mutating func add(_ carried: DockCarried) -> DockItem? {
        land(carried, carried.isWidget ? .widget(.right, .max) : .app(apps.count))
    }

    private mutating func move(_ key: String, to index: Int) {
        let apps = apps
        settings.on(id) { $0.moveApp(key, to: index, among: apps) }
    }

    mutating func takeOut(_ item: DockItem) {
        let pins = pins
        settings.on(id) {
            switch item {
            case .app(let key): if !$0.removeDivider(key) { $0.unpin(key, dock: pins) }
            case .widget(let slot): try? $0.remove(slot)
            }
        }
    }

    /// Where one step left (-1) or right (1) lands `item`: a widget at the apps goes on to their other side; nil at an end.
    func step(_ item: DockItem, by: Int) -> DockDrop? {
        switch item {
        case .app(let key):
            let apps = apps
            guard let from = apps.firstIndex(where: { $0.key == key }), DockSettings.reach(of: key, in: apps)?.contains(from + by) == true else { return nil }
            return .app(from + by)
        case .widget(let slot):
            let shown = shown, side = shown.side(slot), row = shown.widgets(on: side)
            guard let from = row.firstIndex(of: slot) else { return nil }
            if row.indices.contains(from + by) { return .widget(side, from + by) }
            return side == .left && by > 0 ? .widget(.right, 0) : side == .right && by < 0 ? .widget(.left, .max) : nil
        }
    }
}
