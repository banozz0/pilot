import Foundation
import PilotCore

extension SettingsSchema {
    /// The Menu bar page's keys: the top bar's switch, its background and colour, and which bar the page edits.
    /// The switch answers once it went through (it hides the menu bar through System Events and makes room in the
    /// Pilot block); one refused answers bad-value with the page's reason. The items are a list (`pilot bar-items`).
    /// The readings' look and the clock's style, pattern, second zone and events follow (CLI W18); Show exact menu bar items is
    /// `pilot bar exact`, since turning it on asks Allow (it uses Screen Recording, ADR 0012).
    func registerBar(_ bar: BarItemsStore, topBar: TopBarController) {
        register([.bool("topBar.on", "Top bar", page: "menuBar", standard: false, read: { topBar.isOn }, write: { on throws(ControlError) in try await Self.flip(topBar, to: on) })])
        registerBarAppearance(bar)
        // The pill's settings once it ships (PillFeature), so Settings search offers none before.
        if PillFeature.released { registerPill(.forSettings) }
    }

    /// Store-only setters. The isolated bar host never constructs the top-bar switch or a live controller.
    func registerBarAppearance(_ bar: BarItemsStore) {
        let patterns = TopBarClockFormat.presets.map { "\"\($0.title)\"" }.joined(separator: ", ")
        register([
            .choice("bar.background", "Top bar background", note: "The bar's dropdowns, drops and notification cards follow it, as glass when the bar is clear.", page: "menuBar", TopBarBackground.allCases, standard: .solid,
                    read: { bar.background }, write: { value throws(ControlError) in try bar.requireWritable(); bar.background = value }),
            .colour("bar.colour", "Top bar colour", page: "menuBar", read: { bar.colour }, write: { value throws(ControlError) in try bar.requireWritable(); bar.colour = value }),
            .bool("bar.itemColours", "Item colours", note: "Shows the top bar's readings in amber or red when the load is high, and other apps' items in their own colours.",
                  page: "menuBar", standard: true, read: { bar.itemColours }, write: { value throws(ControlError) in try bar.requireWritable(); bar.itemColours = value }),
            .choice("bar.pagePlacement", "The bar the page edits", page: "menuBar", BarPlacement.allCases, standard: .menuBar,
                    read: { bar.pagePlacement }, write: { value throws(ControlError) in try bar.requireWritable(); bar.pagePlacement = value }),
            .choice("bar.readingsLook", "The readings' look in the menu bar", page: "menuBar", BarSettings.ReadingsLook.allCases,
                    standard: BarSettings.defaults.readingsLook, read: { bar.settings.readingsLook }, write: { value throws(ControlError) in try bar.requireWritable(); bar.settings.setReadingsLook(value) }),
            .text("bar.clock", "Clock time", note: "Takes \(patterns) or a date pattern.",
                  page: "menuBar", standard: BarSettings.defaults.clock.rawValue, read: { bar.settings.clock.rawValue },
                  write: { word throws(ControlError) in try bar.requireWritable(); bar.settings.clock = try Self.clock(word) }),
            .choice("bar.clockStyle", "Clock style", note: "The time, the date and time, or two time zones.", page: "menuBar", BarKind.clock.styles,
                    standard: BarSettings.defaults.entry(.clock).style, read: { bar.settings.entry(.clock).style },
                    write: { value throws(ControlError) in try bar.requireWritable(); bar.settings.set(.clock, style: value) }),
            .choice("bar.clockZone", "Clock's second time zone", note: "Used by the style with two time zones.", page: "menuBar",
                    ClockPopover.zoneChoices(bar.settings.clockZone).map { $0.id ?? "none" }, standard: "none",
                    read: { bar.settings.clockZone ?? "none" }, write: { value throws(ControlError) in try bar.requireWritable(); bar.settings.clockZone = value == "none" ? nil : value }),
            .bool("bar.clockEvents", "Calendar events in the clock", note: "Lists your events in the clock's popover.", page: "menuBar", standard: false,
                  read: { bar.settings.clockEvents }, write: { value throws(ControlError) in try bar.requireWritable(); bar.settings.clockEvents = value }),
        ])
    }

    /// The pill's views (spec desktop-controls T7), as Menu bar › Pill edits them: `pill.views` names the views to lead,
    /// the rest following; `pill.hidden` is a set (one must show); `pill.view` is the one the pill shows (not a hidden
    /// one); `pill.extensions` the extensions' ids whose bar items the Extensions view shows, in order, or none. Views:
    /// music, extensions, activity, controls.
    func registerPill(_ store: PillLayoutStore) {
        let all = Pill.View.allCases
        func listed(_ views: [Pill.View]) -> String { views.isEmpty ? "none" : Pill.Layout.names(views) }
        register([
            .text("pill.views", "Pill view order", note: "Separate the views with commas. Views you leave out come after them.", page: "menuBar", standard: listed(all),
                  read: { listed(store.layout.order) }, write: { typed throws(ControlError) in try store.setOrder(Self.views(typed, key: "pill.views")) }),
            .text("pill.hidden", "Hidden pill views", note: "Separate the views with commas, or use none. At least one view has to show.", page: "menuBar", standard: "none",
                  read: { listed(all.filter(store.layout.hidden.contains)) },
                  write: { typed throws(ControlError) in try store.setHidden(Set(Self.views(typed, key: "pill.hidden"))) }),
            .choice("pill.view", "The view the pill shows", page: "menuBar", all, standard: .music,
                    read: { store.layout.current }, write: { view throws(ControlError) in try store.select(view) }),
            .text("pill.extensions", "Extensions in the pill", note: "The ids of the extensions whose bar items show in the Extensions view, separated with commas, or none.", page: "menuBar",
                  standard: "none", read: { store.layout.extensions.isEmpty ? "none" : store.layout.extensions.joined(separator: ",") },
                  write: { typed throws(ControlError) in try store.setExtensions(Self.words(typed, lowercased: false)) }),
        ])
    }

    static func views(_ typed: String, key: String) throws(ControlError) -> [Pill.View] {
        try named(typed, key: key, noun: "view", from: Pill.View.allCases)
    }

    /// A preset's title or a date pattern as the page's field takes it; empty is refused, as the field keeps the old one.
    static func clock(_ word: String) throws(ControlError) -> TopBarClockFormat {
        if let preset = TopBarClockFormat.presets.first(where: { $0.title.caseInsensitiveCompare(word) == .orderedSame }) { return preset.format }
        guard !word.trimmingCharacters(in: .whitespaces).isEmpty else { throw ControlError(.badValue, "the clock is a preset or a date pattern, as HH:mm") }
        return TopBarClockFormat(rawValue: word)
    }
}

extension TopBarController: Flipping {}

extension SettingsSchema {
    /// The busiest-by-memory reading's one setting (the bar's popovers and the dock's): an app's helpers counted under the
    /// app. Its key keeps the name the Stats page gave it.
    func registerStatsBar(_ bar: BarItemsStore) {
        register([
            .bool("stats.combineProcesses", "Count helpers under their app", note: "Busiest by memory then counts an app's helpers as part of the app.", page: "menuBar", standard: false,
                  read: { bar.settings.combineProcesses }, write: { value throws(ControlError) in try bar.requireWritable(); bar.settings.combineProcesses = value }),
        ])
    }
}
