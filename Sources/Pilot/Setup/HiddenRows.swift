import Foundation
import Observation
import SwiftUI

/// The rows hidden from a device list (spec hide-rows, Sven 2026-10-15, Q137), per list, by the keys each row may be
/// saved under, the lasting one first (AudioDevice.keys, ConnectionScreen.keys): macOS names one monitor by several UIDs.
/// Saved in Pilot's defaults; one store, so the System page and the top bar's popovers hide the same rows.
@Observable @MainActor
final class HiddenRows {
    static let shared = HiddenRows()

    enum List: String, CaseIterable {
        case soundOutput, soundInput, displays

        static func sound(_ direction: AudioDirection) -> List { direction == .output ? .soundOutput : .soundInput }
    }

    private(set) var ids: [List: Set<String>]
    @ObservationIgnored private let defaults: UserDefaults
    /// The settings process's: its defaults are a throwaway suite, so each Hide and Show there is sent to the main app,
    /// one row at a time, never this copy's whole list, which may be older than the main app's.
    @ObservationIgnored var mainApp = MainApp.route

    init(defaults: UserDefaults = .pilot()) {
        self.defaults = defaults
        ids = Dictionary(uniqueKeysWithValues: List.allCases.map { ($0, Set(defaults.stringArray(forKey: Self.key($0)) ?? [])) })
    }

    func isHidden(_ keys: [String], in list: List) -> Bool { ids[list]?.contains { Self.names($0, keys) } == true }

    /// Hides the row under its first key, or shows it again: every saved id that names it goes.
    func set(_ keys: [String], hidden: Bool, in list: List) {
        guard let key = keys.first, isHidden(keys, in: list) != hidden else { return }
        var kept = ids[list] ?? []
        if hidden { kept.insert(key) } else { kept = kept.filter { !Self.names($0, keys) } }
        ids[list] = kept
        defaults.set(kept.sorted(), forKey: Self.key(list))
        mainApp?("page-press", ["hide-row", list.rawValue, hidden ? "on" : "off"] + keys)
    }

    /// Whether a saved id names the row with these keys: one of them, or a device's UID from another port or reconnect.
    private static func names(_ saved: String, _ keys: [String]) -> Bool { keys.contains(saved) || keys.first == AudioDevice.lasting(saved) }

    /// A list's rows in their order: those that show, and those folded under Hidden (N). The row in use never folds,
    /// hidden or not; a row with no key never hides.
    func split<Item>(_ items: [Item], in list: List, keys: (Item) -> [String], inUse: (Item) -> Bool) -> (shown: [Item], hidden: [Item]) {
        var shown: [Item] = [], hidden: [Item] = []
        for item in items {
            if !inUse(item), isHidden(keys(item), in: list) { hidden.append(item) } else { shown.append(item) }
        }
        return (shown, hidden)
    }

    static func key(_ list: List) -> String { "hidden.\(list.rawValue)" }
}

/// A device list with Hide on each row that may hide (an eye on hover, or right-click), and the hidden rows folded under
/// one Hidden (N) toggle at its end, dimmed when open, each with Show. The page and the popovers draw their own rows;
/// `row` is told whether it is the list's first. `slot` puts Hide beside rows that end in their own button (the
/// displays popover's); otherwise it sits over the row's free end, where only the row in use has a check.
struct HidingList<Item, Row: View>: View {
    let list: HiddenRows.List
    let items: [Item]
    let keys: (Item) -> [String]
    let name: (Item) -> String
    let inUse: (Item) -> Bool
    var slot = false
    @ViewBuilder let row: (_ item: Item, _ first: Bool) -> Row
    @State private var open = false
    private let store = HiddenRows.shared

    var body: some View {
        let (shown, hidden) = store.split(items, in: list, keys: keys, inUse: inUse)
        ForEach(entries(shown)) { entry in
            let keys = keys(entry.item)
            HidingRow(control: inUse(entry.item) || keys.isEmpty ? nil : (.hide, { store.set(keys, hidden: true, in: list) }), name: name(entry.item), slot: slot) {
                row(entry.item, entry.first)
            }
        }
        if !hidden.isEmpty {
            KitFoldLine(title: "Hidden (\(hidden.count))", open: $open, quiet: true, spoken: "Hidden, \(hidden.count)")
            if open {
                ForEach(entries(hidden, after: shown.count)) { entry in
                    let keys = keys(entry.item)
                    HidingRow(control: (.show, { store.set(keys, hidden: false, in: list) }), name: name(entry.item), slot: slot) {
                        row(entry.item, false).opacity(0.45)
                    }
                }
            }
        }
    }

    private struct Entry: Identifiable {
        let id: String
        let item: Item
        let first: Bool
    }

    /// Rows named by their first key, so hiding one moves it instead of renaming every row under it; one with no key, or
    /// one whose key an earlier row holds, by its place.
    private func entries(_ items: [Item], after: Int = 0) -> [Entry] {
        var seen = Set<String>()
        return items.enumerated().map { i, item in
            let key = keys(item).first.flatMap { seen.insert($0).inserted ? $0 : nil } ?? "#\(after + i)"
            return Entry(id: key, item: item, first: after + i == 0)
        }
    }
}

/// One row with its Hide or Show at the trailing edge: Hide shows on hover, Show always; both are in the row's right-click
/// menu. With `slot` every row keeps the room, so the rows' own trailing buttons line up.
private struct HidingRow<Content: View>: View {
    enum Verb: String { case hide = "Hide", show = "Show" }

    let control: (verb: Verb, run: () -> Void)?
    let name: String
    let slot: Bool
    @ViewBuilder let content: Content
    @State private var hovered = false

    var body: some View {
        Group {
            if slot {
                HStack(spacing: 4) { content; button.frame(width: 22) }
            } else {
                content.overlay(alignment: .trailing) { button.padding(.trailing, 6) }
            }
        }
        .onHover { inside in withAnimation(Kit.change) { hovered = inside } }
        .contextMenu { if let control { Button("\(control.verb.rawValue) \(name)", action: control.run) } }
    }

    @ViewBuilder private var button: some View {
        if let control {
            let shows = control.verb == .show || hovered
            IconButton(symbol: control.verb == .hide ? "eye.slash" : "eye", label: "\(control.verb.rawValue) \(name)", size: 22, glyph: 12,
                       action: control.run)
                .opacity(shows ? 1 : 0).allowsHitTesting(shows).accessibilityHidden(!shows)
        }
    }
}
