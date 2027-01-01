import Foundation

/// Pilot's dock (spec Projects/Pilot/specs/pilot-dock.html, look A, Sven 2026-11-13, Q199 and Q200): a centred pill at the
/// bottom of every screen holding the macOS Dock's pins, then the running apps, then its widgets (DockWidget).
/// While it is on, the macOS Dock hides itself through its own auto-hide; Sven's setting comes back when it goes off or
/// Pilot quits.

/// One app the macOS Dock keeps, as its `persistent-apps` names it.
public struct DockPin: Codable, Equatable, Sendable {
    public let bundleID: String?
    public let url: URL
    public let name: String

    public init(bundleID: String?, url: URL, name: String) { self.bundleID = bundleID; self.url = url; self.name = name }

    /// What Pilot's own pin list knows it by: its bundle id, else its path.
    public var key: String { bundleID ?? url.path(percentEncoded: false) }
}

/// The macOS Dock's pins, read from `com.apple.dock` and never written (spec: "read only, never written").
public enum DockPins {
    /// The Dock shows Finder first whatever its list says, and its list never names it.
    public static let finder = DockPin(bundleID: "com.apple.finder", url: URL(filePath: "/System/Library/CoreServices/Finder.app", directoryHint: .isDirectory),
                                       name: "Finder")

    /// Finder, then each app tile of `persistent-apps` in the Dock's order; spacers, folders and tiles with no app are skipped.
    public static func parse(_ persistentApps: [Any]?) -> [DockPin] {
        let tiles = (persistentApps ?? []).compactMap { $0 as? [String: Any] }
        let pins = tiles.compactMap { tile -> DockPin? in
            guard (tile["tile-type"] as? String ?? "file-tile") == "file-tile", let data = tile["tile-data"] as? [String: Any],
                  let raw = (data["file-data"] as? [String: Any])?["_CFURLString"] as? String,
                  let url = URL(string: raw), url.isFileURL, url.pathExtension == "app" else { return nil }
            let label = (data["file-label"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            return DockPin(bundleID: data["bundle-identifier"] as? String, url: url, name: label ?? url.deletingPathExtension().lastPathComponent)
        }
        return [finder] + pins.filter { $0.bundleID != finder.bundleID }
    }

    /// The pins in a Dock preferences file (the sandbox's copy).
    public static func read(file: URL) -> [DockPin] {
        let plist = (try? Data(contentsOf: file)).flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        return parse(plist?["persistent-apps"] as? [Any])
    }

    /// The live Dock's pins, through CFPreferences after a sync, so a pin added since the last read shows.
    public static func readLive() -> [DockPin] {
        let domain = "com.apple.dock" as CFString
        CFPreferencesAppSynchronize(domain)
        return parse(CFPreferencesCopyAppValue("persistent-apps" as CFString, domain) as? [Any])
    }
}

/// An app running now, as the dock lists it.
public struct DockRunning: Equatable, Sendable {
    public let bundleID: String?
    public let url: URL?
    public let name: String
    public let pid: Int32

    public init(bundleID: String?, url: URL?, name: String, pid: Int32) { self.bundleID = bundleID; self.url = url; self.name = name; self.pid = pid }
}

/// One icon in the dock.
public struct DockApp: Equatable, Sendable {
    public let bundleID: String?
    public let url: URL?
    public let name: String
    public let pinned: Bool
    /// Its process while it runs.
    public let pid: Int32?
    /// The windows Pilot's tiler lists for it, on every workspace.
    public let windows: Int
    public let front: Bool
    /// A divider (DockDivider), not an app: it opens nothing.
    public let divider: Bool

    public init(bundleID: String?, url: URL?, name: String, pinned: Bool, pid: Int32?, windows: Int, front: Bool, divider: Bool = false) {
        self.bundleID = bundleID; self.url = url; self.name = name; self.pinned = pinned; self.pid = pid; self.windows = windows; self.front = front
        self.divider = divider
    }

    public var running: Bool { pid != nil }
    /// Its identity in the dock's row: its key, and a running app that is not kept its process too, so two of one app
    /// never share one.
    public var dragID: String { pinned ? key : "\(key)#\(pid ?? 0)" }
    /// What Pilot's own pin list knows it by, as DockPin.key.
    public var key: String { bundleID ?? url?.path(percentEncoded: false) ?? name }
    /// The dots under it: one per window, at most three; a running app with no window listed keeps one, as the Dock's does.
    public var dots: Int { running ? min(max(windows, 1), DockApps.mostDots) : 0 }
    /// What a click does by the dock's listing: open or bring it forward, focus its one window, or list its windows to
    /// pick one. The press itself reads the minimized windows again (DockPress), so a window minimized since is restored.
    public var click: DockClick { windows >= 2 ? .listWindows : windows == 1 ? .focusWindow : .activate }
}

public enum DockClick: String, Equatable, Sendable { case activate, focusWindow, listWindows }

/// A divider (Sven, 2026-12-08: "i want to be able to create dividers in dock"): a thin line among the pins, in one icon's
/// place so it drags and magnifies as an icon does, opening nothing. Known by its id in a dock's `dividers` and placed by
/// its key in that dock's `order`; a divider the order does not name stands last among the pins.
public enum DockDivider {
    public static let prefix = "divider:"

    public static func key(_ id: String) -> String { prefix + id }
    public static func id(of key: String) -> String? { key.hasPrefix(prefix) ? String(key.dropFirst(prefix.count)) : nil }

    /// Its place in the dock's row: a pin, so it keeps to the pins' run.
    public static func app(_ id: String) -> DockApp {
        DockApp(bundleID: nil, url: nil, name: key(id), pinned: true, pid: nil, windows: 0, front: false, divider: true)
    }
}

/// A click on an app as it is pressed (Sven on build 2540: a minimized app's click did nothing, the menu's Open worked):
/// the dock's listing follows workspace changes only, so a window minimized since still counts, and focusing it is
/// refused. `minimized` is the app's windows the tiler holds minimized now, the last the one minimized last: they are
/// taken out first, and with none left open that one comes back, as the macOS Dock brings it back.
public enum DockPress: Equatable, Sendable {
    case activate
    case focus(Int)
    case list([AeroWindow])
    case unminimize(Int)

    public static func of(_ windows: [AeroWindow], minimized: [AeroWindow]) -> DockPress {
        let held = Set(minimized.map(\.id))
        let open = windows.filter { !held.contains($0.id) && !$0.isMinimized }
        if open.count >= 2 { return .list(open) }
        if let one = open.first { return .focus(one.id) }
        return minimized.last.map { .unminimize($0.id) } ?? .activate
    }
}

/// An app's right-click menu in the dock (Sven on build 2454): Open, its windows, Show in Finder (Pilot's own file
/// window went, Sven 2026-12-05), Keep in Dock or Remove from Dock (Pilot's own pins), Quit. Sections, a separator between each.
/// After the windows, while Tiling is on, Move to workspace (Sven, 2026-12-06: "the dock i should be able to move apps from
/// a workspace to another"): a submenu of the kept workspaces, the ones holding the app's windows checked.
public enum DockMenuItem: Equatable, Sendable {
    case open
    case window(id: Int, title: String, workspace: String)
    case moveTo(workspaces: [String], marked: [String])
    case showInFinder, keepInDock, removeFromDock, quit
    /// A divider after this app (DockDivider); a divider's own menu removes it.
    case addDivider, removeDivider
    /// The docks to switch to (DockSet), the shown one ticked.
    case docks([String], shown: String)
    /// The widget beside the icon (spec dock-widgets): a submenu of the sizes, this one ticked.
    case widget(DockAppWidgetSize)

    public var title: String {
        switch self {
        case .open: "Open"
        case .window(_, let title, let workspace): "\(title)  ·  WS \(workspace)"
        case .moveTo: "Move to workspace"
        case .showInFinder: "Show in Finder"
        case .keepInDock: "Keep in Dock"
        case .removeFromDock: "Remove from Dock"
        case .quit: "Quit"
        case .addDivider: "Add divider"
        case .removeDivider: "Remove divider"
        case .docks: "Docks"
        case .widget: "Widget"
        }
    }

    /// A row of Move to workspace's submenu.
    public static func workspaceTitle(_ workspace: String) -> String { "Workspace \(workspace)" }

    /// `windows` are the app's own, from Pilot's tiler; `workspaces` the kept ones, none while Tiling is off, which leaves
    /// Move to workspace out, as does an app with no window to move. Finder can be neither taken out nor quit, as in the Dock.
    /// `docks` are every dock by name and `shown` the one shown: a Docks submenu ends the menu once there is more than All.
    /// `widget` is the size of the widget beside the icon for an app that can have one (DockAppWidgetKind), a Widget
    /// submenu after Add divider; nil leaves it out.
    public static func menu(_ app: DockApp, windows: [AeroWindow], workspaces: [String] = [], docks: [String] = [], shown: String = DockSet.all,
                            widget: DockAppWidgetSize? = nil) -> [[DockMenuItem]] {
        let switcher: [DockMenuItem] = docks.count > 1 ? [.docks(docks, shown: shown)] : []
        if app.divider { return [[.removeDivider], switcher].filter { !$0.isEmpty } }
        let finder = app.bundleID == DockPins.finder.bundleID
        let move: [DockMenuItem] = workspaces.isEmpty || windows.isEmpty ? []
            : [.moveTo(workspaces: workspaces, marked: workspaces.filter { workspace in windows.contains { $0.workspace == workspace } })]
        return [
            [.open],
            windows.map { .window(id: $0.id, title: $0.title.isEmpty ? app.name : $0.title, workspace: $0.workspace) } + move,
            app.url == nil ? [] : [.showInFinder],
            (finder ? [] : [app.pinned ? .removeFromDock : .keepInDock]) + [.addDivider] + (finder ? [] : widget.map { [.widget($0)] } ?? []),
            app.running && !finder ? [.quit] : [],
            switcher,
        ].filter { !$0.isEmpty }
    }
}

public enum DockApps {
    public static let mostDots = 3

    /// The pins in the Dock's order, then every other running app in launch order. `windows` counts each app's windows by
    /// bundle id; `front` is the front app's.
    public static func list(pins: [DockPin], running: [DockRunning], windows: [String: Int], front: String?) -> [DockApp] {
        func app(_ bundleID: String?, url: URL?, name: String, pinned: Bool, pid: Int32?) -> DockApp {
            DockApp(bundleID: bundleID, url: url, name: name, pinned: pinned, pid: pid,
                    windows: pid == nil ? 0 : bundleID.flatMap { windows[$0] } ?? 0, front: pid != nil && bundleID != nil && bundleID == front)
        }
        // One app by its ids (SameApp), else its path: the Dock's pin can keep an id the app no longer runs under
        // (Ghostex's dev build's on its release), which showed the pin dotless and the app again after it (Sven on build 2687).
        func matches(_ pin: DockPin, _ run: DockRunning) -> Bool {
            if let id = pin.bundleID, let other = run.bundleID, SameApp.ids(id).contains(other) { return true }
            return run.url?.standardizedFileURL == pin.url.standardizedFileURL
        }
        var left = running
        let pinned = pins.map { pin in
            let run = left.firstIndex { matches(pin, $0) }.map { left.remove(at: $0) }
            return app(pin.bundleID ?? run?.bundleID, url: pin.url, name: pin.name, pinned: true, pid: run?.pid)
        }
        return pinned + left.map { app($0.bundleID, url: $0.url, name: $0.name, pinned: false, pid: $0.pid) }
    }
}

/// The dock's size: its icons' side in points.
public enum DockSize: String, Codable, CaseIterable, Sendable {
    case small, medium, large

    public var icon: Double {
        switch self {
        case .small: 40
        case .medium: 48
        case .large: 56
        }
    }

    /// The room over the icons, the dot's lane under them and its gap, and the room under the lane (look A, round 2).
    public static let top = 8.0, laneGap = 4.0, lane = 5.0, bottom = 5.0
    /// The pill's height: the icon, its dot's lane, and the room above and below.
    public var pill: Double { Self.top + icon + Self.laneGap + Self.lane + Self.bottom }
    /// Hover magnification falls to none `reachIcons` icons either side of the pointer.
    public static let reachIcons = 3.0
    /// What the dock's box adds while the pointer is over its icons at `magnify`: above, the tallest magnified icon's
    /// growth; across, the most the bell widens the row (its area, `reachIcons` icons at half the growth). Never part of
    /// `room`; nothing with magnification off, so no box above the pill ever takes the windows' clicks.
    public func reach(_ magnify: DockMagnification) -> (width: Double, height: Double) {
        let grow = magnify.scale - 1
        return (width: (Self.reachIcons * icon * grow).rounded(.up), height: (icon * grow).rounded(.up))
    }
    /// The pill's gap to the screen's bottom edge while it floats.
    public static let margin = 8.0
    /// The pill's gap to the screen's bottom edge: none attached (rice round, Sven 2026-11-13, Q222).
    public static func margin(_ placement: DockPlacement) -> Double { placement == .attached ? 0 : margin }
    /// What the tiler keeps clear at the bottom of each screen: the pill and its gap.
    public func room(_ placement: DockPlacement) -> Int { Int((pill + Self.margin(placement)).rounded(.up)) }
    /// The visualizer's tallest bar (rice round): half again the pill, so the tallest rise past the room into the space
    /// over it, where windows stand in front of them.
    public var tallestBar: Double { (pill * 1.5).rounded() }
}

/// Where the pill stands (rice round, Sven 2026-11-13, Q220 A and Q222: "how its attatched to the very bottom of the
/// screen thats probably the most part i want"): flush on the screen's bottom edge, its bottom corners square on it, or
/// floating 8 pt over it with every corner round (look A, round 2).
public enum DockPlacement: String, Codable, CaseIterable, Sendable {
    case attached, floating

    public var title: String { rawValue.capitalized }
}

/// The icons' colours (rice round, Sven 2026-11-13, Q221 and Q222: "if we do tinted icons they should match the theme"):
/// their own, or each recoloured from the theme, its tile from the accent sunk into the ground and its glyph from the
/// accent lifted toward the ink, again at every theme change.
public enum DockIconTint: String, Codable, CaseIterable, Sendable {
    case off, theme

    public var title: String { rawValue.capitalized }
}

/// When the visualizer listens (rice round): while the Mac's output device runs for some app, and, when the now-playing
/// reader can say, while it says a player plays, so a paused player that keeps the device open (a browser, Spotify)
/// never keeps the tap running. `playing` nil is a reader that cannot say: the device alone decides, and the bars settle
/// after `settle` seconds of silence.
public enum DockAudioGate {
    public static let settle = 2.0

    public static func open(deviceRunning: Bool, playing: Bool?) -> Bool { deviceRunning && playing != false }
}

/// Hover magnification (round 4, Sven 2026-11-13: the Dock page's Magnification): the icon under the pointer this many
/// times its size. Medium is round 2's, the Dock's own default look.
public enum DockMagnification: String, Codable, CaseIterable, Sendable {
    case off, small, medium, large

    public var scale: Double {
        switch self {
        case .off: 1
        case .small: 1.25
        case .medium: 1.5
        case .large: 1.75
        }
    }

    public var title: String { rawValue.capitalized }
}

/// A widget's own choices (round 4, Sven 2026-11-13: "customise widgets aswell"), one field per widget that has any, so
/// a later choice (round 5's battery looks, clocks) is one more field read with its default.
public struct DockWidgetOptions: Codable, Equatable, Sendable {
    /// System stats: the readings it shows, any the top bar's stats items read, in MenuBarStats.Stat's order.
    public var stats: [MenuBarStats.Stat]
    /// System stats' busiest apps (round 5): by CPU, by memory; none by default, as each reads the process list.
    public var topApps: [DockTopApp] = []
    /// Battery's look (round 5): its value as text, a ring, a gauge or dots.
    public var batteryLook: DockBatteryLook = .text
    /// Battery: the Bluetooth devices' batteries beside the Mac's own reading (its battery or its draw).
    public var batteryDevices = false
    /// Clock's look, its world clocks (time zone ids, three at most) and its sunrise and sunset.
    public var clockLook: DockClockLook = .digital
    public var zones: [String] = []
    public var sun = true
    /// Quick toggles' buttons, in their order.
    public var toggles: [DockToggle] = DockToggle.allCases
    /// The Shortcut Do Not Disturb runs (macOS gives apps no switch for Focus); empty opens Focus settings.
    public var dndShortcut = ""
    /// Recent files' stacks, in their order.
    public var stacks: [DockStack] = DockStack.allCases

    public static let defaultStats: [MenuBarStats.Stat] = [.cpu, .ram]
    public static let mostZones = 3

    public init(stats: [MenuBarStats.Stat] = DockWidgetOptions.defaultStats) { self.stats = stats }

    /// Every field read with its default when absent or unreadable, a list by name so a value a later Pilot adds is
    /// dropped, never the whole list: a relaunch keeps every choice an older Pilot saved.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func names<T: RawRepresentable<String>>(_ key: CodingKeys, _: T.Type) -> [T]? {
            ((try? c.decodeIfPresent([String].self, forKey: key)) ?? nil).map { $0.compactMap(T.init(rawValue:)) }
        }
        func value<T: Decodable>(_ key: CodingKeys, _ standard: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? standard }
        stats = names(.stats, MenuBarStats.Stat.self) ?? Self.defaultStats
        topApps = names(.topApps, DockTopApp.self) ?? []
        batteryLook = value(.batteryLook, DockBatteryLook.text)
        batteryDevices = value(.batteryDevices, false)
        clockLook = value(.clockLook, DockClockLook.digital)
        zones = value(.zones, [String]())
        sun = value(.sun, true)
        toggles = names(.toggles, DockToggle.self) ?? DockToggle.allCases
        dndShortcut = value(.dndShortcut, "")
        stacks = names(.stacks, DockStack.self) ?? DockStack.allCases
    }

    /// Picks `stats` for System stats, each once, in the stats' own order; none leaves them as they are.
    public mutating func pick(_ picked: [MenuBarStats.Stat]) {
        guard !picked.isEmpty else { return }
        stats = MenuBarStats.Stat.allCases.filter(picked.contains)
    }

    /// Sets one choice by its name as `pilot dock option` takes it, from words; throws why a value does not read.
    public mutating func set(_ name: String, _ words: [String]) throws(DockOptionError) {
        func each<T: RawRepresentable<String> & CaseIterable & Equatable>(_: T.Type) throws(DockOptionError) -> [T] {
            var found: [T] = []
            for word in words.flatMap({ $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() } }) where !word.isEmpty {
                guard let one = T(rawValue: word) else { throw .badValue(name, word, T.allCases.map(\.rawValue)) }
                if !found.contains(one) { found.append(one) }
            }
            return found
        }
        func one<T: RawRepresentable<String> & CaseIterable & Equatable>(_ type: T.Type) throws(DockOptionError) -> T {
            let found = try each(type)
            guard found.count == 1 else { throw .badValue(name, words.joined(separator: " "), T.allCases.map(\.rawValue)) }
            return found[0]
        }
        func flag() throws(DockOptionError) -> Bool {
            switch words.first?.lowercased() {
            case "on", "true", "yes": return true
            case "off", "false", "no": return false
            default: throw .badValue(name, words.joined(separator: " "), ["on", "off"])
            }
        }
        switch name {
        case "stats": pick(try each(MenuBarStats.Stat.self))
        case "top-apps": topApps = DockTopApp.allCases.filter(try each(DockTopApp.self).contains)
        case "battery-look": batteryLook = try one(DockBatteryLook.self)
        case "battery-devices": batteryDevices = try flag()
        case "clock-look": clockLook = try one(DockClockLook.self)
        case "zones":
            let ids = words.flatMap { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }.filter { !$0.isEmpty }
            if let bad = ids.first(where: { TimeZone(identifier: $0) == nil }) { throw .badValue(name, bad, ["a time zone id, Asia/Tokyo"]) }
            zones = Array(ids.prefix(Self.mostZones))
        case "sun": sun = try flag()
        case "toggles": toggles = try each(DockToggle.self)
        case "dnd-shortcut": dndShortcut = words.joined(separator: " ").trimmingCharacters(in: .whitespaces)
        case "stacks": stacks = try each(DockStack.self)
        default: throw .unknown(name)
        }
    }

    /// Each choice by its name and value, as `pilot dock option` reads them.
    public var named: [(String, String)] {
        [("stats", stats.map(\.rawValue).joined(separator: " ")), ("top-apps", topApps.map(\.rawValue).joined(separator: " ")),
         ("battery-look", batteryLook.rawValue), ("battery-devices", batteryDevices ? "on" : "off"), ("clock-look", clockLook.rawValue),
         ("zones", zones.joined(separator: " ")), ("sun", sun ? "on" : "off"), ("toggles", toggles.map(\.rawValue).joined(separator: " ")),
         ("dnd-shortcut", dndShortcut), ("stacks", stacks.map(\.rawValue).joined(separator: " "))]
    }
}

public enum DockOptionError: Error, Equatable, CustomStringConvertible {
    case unknown(String), badValue(String, String, [String])

    public var description: String {
        switch self {
        case .unknown(let name): "no dock option \(name): " + DockWidgetOptions().named.map(\.0).joined(separator: ", ")
        case .badValue(let name, let word, let choices): "\(name) takes " + choices.joined(separator: ", ") + ", not \(word)"
        }
    }
}

extension TopBarBackground: Codable {}

/// The dock's choices, saved as one (`dock.settings`).
public struct DockSettings: Codable, Equatable, Sendable {
    public var size: DockSize
    /// What it stands on, the top bar's own choice (round 4, Sven 2026-11-13: "solid, glass and clear like everything
    /// else"): Glass by default.
    public var style: TopBarBackground = .glass
    public var magnify: DockMagnification = .medium
    /// All's widgets, and every dock's without a list of its own (DockSet.widgets).
    private var allWidgets: [DockSlot]
    private var allLeft: [DockSlot] = []
    public var options = DockWidgetOptions()
    /// Pilot's own pins over the macOS Dock's, whose list is read and never written (spec pilot-dock; Sven on build 2454:
    /// Keep in Dock and Remove from Dock): apps kept past the Dock's own, and the Dock's pins taken out, by `DockPin.key`.
    public var kept: [DockPin] = []
    public var removed: [String] = []
    /// Rice round (Sven 2026-11-13, Q220 A, Q221, Q222): attached to the screen's foot by default, icons in the theme's
    /// colours, the visualizer off until switched on (its switch asks macOS for System Audio Recording).
    public var placement: DockPlacement = .attached
    public var tint: DockIconTint = .theme
    public var visualizer = false
    /// The apps in Sven's order (spec drag-reorder, 2026-11-14), by DockApp.key, as a drag last left them: the ones named
    /// come first in their run, the rest after in the Dock's order, so a pin new to the macOS Dock lands last. The
    /// macOS Dock's own list is never written.
    public var order: [String] = []
    /// The dividers' ids (DockDivider), placed by `order`. A key of its own, so a Pilot from before them reads the rest.
    public var dividers: [String] = []
    /// The named docks (DockSet), and the one shown by its id; nil shows All, which is `kept`, `removed`, `order` and
    /// `dividers` above, so a Pilot from before the sets reads All's pins.
    public var sets: [DockSet] = []
    public var active: String?
    /// The dock each workspace shows, a dock's id (`DockSet.allID` is All) by the workspace's number, so a number is on one
    /// dock at a time (Sven, 2026-12-12: "a number chosen on 1 dock cant be chosen on another"). One not named here shows
    /// `active`, the dock on all workspaces.
    public var byWorkspace: [String: String] = [:]
    /// The widget beside each app's icon (DockAppWidget, spec dock-widgets), by its bundle id: one choice per app, on every
    /// dock. A key of its own, so a Pilot from before them reads the rest.
    public var appWidgets: [String: DockAppWidget] = [:]
    /// The dock shown over `active` on a workspace with one of its own (`standing`), nil anywhere else. Never saved: a switch
    /// writes nothing, and `active` stays the default to come back to.
    public private(set) var here: Here?
    public struct Here: Hashable, Sendable {
        /// A set's id; nil is All.
        public var id: String?
        public init(id: String?) { self.id = id }
    }

    /// Every field but `here`; All's widgets under the two keys they had before the docks kept their own.
    private enum CodingKeys: String, CodingKey {
        case size, style, magnify, allWidgets = "widgets", options, allLeft = "left", kept, removed, placement, tint, visualizer, order, dividers, sets, active, byWorkspace, appWidgets
    }

    public init(size: DockSize = .medium, widgets: [DockSlot] = DockSlot.defaults) { self.size = size; allWidgets = widgets }

    /// What the tiler keeps clear at the foot of each screen.
    public var room: Int { size.room(placement) }

    /// The set shown, nil for All, and its place in `sets`.
    public var shown: DockSet? { shownIndex.map { sets[$0] } }
    private var shownIndex: Int? { (here.map(\.id) ?? active).flatMap { id in sets.firstIndex { $0.id == id } } }

    /// The shown dock's dividers and order: All's own fields, or the shown set's.
    public var shownDividers: [String] {
        get { shown?.dividers ?? dividers }
        set { if let i = shownIndex { sets[i].dividers = newValue } else { dividers = newValue } }
    }
    public var shownOrder: [String] {
        get { shown?.order ?? order }
        set { if let i = shownIndex { sets[i].order = newValue } else { order = newValue } }
    }

    private var shownWidgets: DockWidgetList {
        get { shown?.widgets ?? DockWidgetList(on: allWidgets, left: allLeft) }
        set { if let i = shownIndex { sets[i].widgets = newValue } else { (allWidgets, allLeft) = (newValue.on, newValue.left) } }
    }
    /// The shown dock's widgets in Sven's order (design round 3, Q215): any of the eleven, each once, and installed
    /// extensions' bar answers (round 4). A set shows All's until a change here gives it a list of its own.
    public var widgets: [DockSlot] {
        get { shownWidgets.on }
        set { shownWidgets.on = newValue }
    }
    /// The widgets drawn on the left of the apps (Sven, 2026-11-13: "widgets can be set left or right side of apps"),
    /// the top bar's sides; the rest on the right. Each keeps its place in `widgets` within its side.
    public var left: [DockSlot] {
        get { shownWidgets.left }
        set { shownWidgets.left = newValue }
    }

    /// Gives the shown set All's widgets again.
    public mutating func shareWidgets() { if let i = shownIndex { sets[i].widgets = nil } }

    /// `edit` on the dock `id` (nil is All) as if it were the one shown, whichever shows.
    public mutating func on<T, E: Error>(_ id: String?, _ edit: (inout DockSettings) throws(E) -> T) throws(E) -> T {
        let showing = here
        here = Here(id: id)
        defer { here = showing }
        return try edit(&self)
    }

    /// A copy that shows the dock `id` (nil is All), to read that dock's apps and widgets.
    public func showing(_ id: String?) -> DockSettings { standing(Here(id: id)) }

    /// The dock's pins: a set's own, Finder first; All's, the macOS Dock's (`dock`, Finder first) less the ones taken out,
    /// then the ones kept, in order.
    public func pinned(_ dock: [DockPin]) -> [DockPin] { pinned(dock, of: shown) }

    /// `set`'s pins, shown or not; nil is All.
    public func pinned(_ dock: [DockPin], of set: DockSet?) -> [DockPin] {
        if let set { return [DockPins.finder] + set.pins.filter { $0.key != DockPins.finder.key } }
        let keys = Set(dock.map(\.key))
        return dock.filter { !removed.contains($0.key) } + kept.filter { !keys.contains($0.key) }
    }

    /// The Dock's pins taken out of Pilot's dock, in the Dock's order: the Dock page lists them to bring back, as one not
    /// running shows nowhere else (Sven on build 2687).
    /// All's alone: a set never holds the Dock's list.
    public func taken(_ dock: [DockPin]) -> [DockPin] { shown == nil ? dock.filter { removed.contains($0.key) } : [] }

    /// Keep in Dock: in a set, the app joins its pins; in All, an app the Dock's list holds comes back, any other joins
    /// the end.
    public mutating func keep(_ pin: DockPin, dock: [DockPin]) {
        if let i = shownIndex {
            if pin.key != DockPins.finder.key, !sets[i].pins.contains(where: { $0.key == pin.key }) { sets[i].pins.append(pin) }
            return
        }
        removed.removeAll { $0 == pin.key }
        if !dock.contains(where: { $0.key == pin.key }), !kept.contains(where: { $0.key == pin.key }) { kept.append(pin) }
    }

    /// Remove from Dock: one Pilot kept goes; one of the Dock's is taken out of Pilot's dock alone. Finder stays, as in the Dock.
    public mutating func unpin(_ key: String, dock: [DockPin]) {
        guard key != DockPins.finder.key else { return }
        if let i = shownIndex { return sets[i].pins.removeAll { $0.key == key } }
        kept.removeAll { $0.key == key }
        if dock.contains(where: { $0.key == key }), !removed.contains(key) { removed.append(key) }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        size = (try? c.decode(DockSize.self, forKey: .size)) ?? .medium
        style = (try? c.decodeIfPresent(TopBarBackground.self, forKey: .style)) ?? .glass
        magnify = (try? c.decodeIfPresent(DockMagnification.self, forKey: .magnify)) ?? .medium
        // Saved as names (DockSlot's Codable): a list from before round 3 reads through DockSlot.migrated.
        allWidgets = (try? c.decode([String].self, forKey: .allWidgets)).map(DockSlot.migrated) ?? DockSlot.defaults
        allLeft = (try? c.decodeIfPresent([String].self, forKey: .allLeft)).map { $0?.compactMap(DockSlot.init(name:)) ?? [] } ?? []
        options = (try? c.decodeIfPresent(DockWidgetOptions.self, forKey: .options)) ?? DockWidgetOptions()
        kept = (try? c.decodeIfPresent([DockPin].self, forKey: .kept)) ?? []
        removed = (try? c.decodeIfPresent([String].self, forKey: .removed)) ?? []
        placement = (try? c.decodeIfPresent(DockPlacement.self, forKey: .placement)) ?? .attached
        tint = (try? c.decodeIfPresent(DockIconTint.self, forKey: .tint)) ?? .theme
        visualizer = (try? c.decodeIfPresent(Bool.self, forKey: .visualizer)) ?? false
        order = (try? c.decodeIfPresent([String].self, forKey: .order)) ?? []
        dividers = (try? c.decodeIfPresent([String].self, forKey: .dividers)) ?? []
        sets = (try? c.decodeIfPresent([DockSet].self, forKey: .sets)) ?? []
        active = (try? c.decodeIfPresent(String.self, forKey: .active)) ?? nil
        byWorkspace = (try? c.decodeIfPresent([String: String].self, forKey: .byWorkspace)) ?? [:]
        // Entry by entry, so one this Pilot cannot read (a newer widget) drops alone.
        appWidgets = ((try? c.decodeIfPresent([String: Lenient<DockAppWidget>].self, forKey: .appWidgets)) ?? [:]).compactMapValues(\.value)
    }

    /// The size of the widget beside `app`'s icon: none for a divider or an app with no widget.
    public func widgetSize(_ app: DockApp) -> DockAppWidgetSize {
        guard !app.divider, let id = app.bundleID else { return .none }
        return appWidgets[id]?.size ?? .none
    }

    /// Gives `app` a widget of `size`, reading `kind`; None takes it away.
    public mutating func setWidget(_ size: DockAppWidgetSize, kind: DockAppWidgetKind, for app: DockApp) {
        guard let id = app.bundleID, !app.divider else { return }
        appWidgets[id] = size == .none ? nil : DockAppWidget(kind: kind, size: size)
    }

    /// The apps in Pilot's order: the pins and the dividers, then the running apps, each run sorted by `order`, the
    /// ones it does not name after the ones it does in the order they came. Finder stays first, as in the Dock.
    public func arranged(_ apps: [DockApp]) -> [DockApp] {
        let pins = apps.firstIndex { !$0.pinned } ?? apps.count
        let apps = Array(apps[..<pins]) + shownDividers.map(DockDivider.app) + apps[pins...]
        let order = shownOrder
        guard !order.isEmpty else { return apps }
        let rank = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: min), finder = DockPins.finder.key
        // Each app ranked once: its run (pins first), its place in the order (Finder ahead of all), then where it came.
        let ranked = apps.enumerated().map { i, app in
            let key = app.key
            return (run: app.pinned ? 0 : 1, rank: key == finder ? -1 : rank[key] ?? .max, at: i)
        }
        return ranked.sorted { ($0.run, $0.rank, $0.at) < ($1.run, $1.rank, $1.at) }.map { apps[$0.at] }
    }

    /// The places an app can be dragged to in `apps` (as `arranged` shows them): its own run, the pins or the running
    /// apps, never before Finder. Nil for Finder, which stays first, or an app not there.
    public static func reach(of key: String, in apps: [DockApp]) -> ClosedRange<Int>? {
        guard key != DockPins.finder.key, let from = apps.firstIndex(where: { $0.key == key }) else { return nil }
        let pinned = apps[from].pinned, run = apps.indices.filter { apps[$0].pinned == pinned }
        let finder = apps.first.map { $0.pinned && $0.key == DockPins.finder.key } ?? false
        return max(run.first!, pinned && finder ? 1 : 0)...run.last!
    }

    /// A drop of the app `key` at `index` among `apps` (as `arranged` shows them), held to its own run: the order
    /// becomes every app shown now, so an app gone since the last drag drops out of it. Pins alone (the
    /// Dock page's list) leave the running apps the places they had.
    public mutating func moveApp(_ key: String, to index: Int, among apps: [DockApp]) {
        guard let reach = Self.reach(of: key, in: apps), let from = apps.firstIndex(where: { $0.key == key }) else { return }
        var keys = apps.map(\.key)
        keys.remove(at: from)
        keys.insert(key, at: min(max(index, reach.lowerBound), reach.upperBound))
        shownOrder = keys + (apps.allSatisfy(\.pinned) ? shownOrder.filter { !keys.contains($0) } : [])
    }

    /// Add divider: a new one after the pin `key`, else last among the pins (after Finder at least), in `apps` as
    /// `arranged` shows them. The order keeps the places it held of apps not shown now. Its key back.
    @discardableResult
    public mutating func addDivider(after key: String?, among apps: [DockApp]) -> String {
        let id = String((shownDividers.compactMap { Int($0) }.max() ?? 0) + 1), new = DockDivider.key(id)
        shownDividers.append(id)
        let pins = apps.lastIndex(where: \.pinned).map { $0 + 1 } ?? 0
        let after = key.flatMap { key in apps.firstIndex { $0.key == key && $0.pinned } }.map { $0 + 1 } ?? pins
        let finder = apps.first?.key == DockPins.finder.key ? 1 : 0
        var keys = apps.map(\.key)
        keys.insert(new, at: max(after, finder))
        shownOrder = keys + shownOrder.filter { !keys.contains($0) }
        return new
    }

    /// Remove divider, by its key; false when there is no such divider.
    @discardableResult
    public mutating func removeDivider(_ key: String) -> Bool {
        guard let id = DockDivider.id(of: key), shownDividers.contains(id) else { return false }
        shownDividers.removeAll { $0 == id }
        shownOrder.removeAll { $0 == key }
        return true
    }

    // MARK: Dock sets

    /// Every dock by name, All first.
    public var docks: [String] { [DockSet.all] + sets.map(\.name) }
    public var shownName: String { shown?.name ?? DockSet.all }
    /// The docks not shown, All first among them as nil.
    public var others: [DockSet?] { everyDock.filter { $0?.id != shown?.id } }
    /// Every dock, All first as nil.
    public var everyDock: [DockSet?] { [nil] + sets.map(Optional.some) }

    /// A dock by its name (any case) or id; All is nil.
    public func dock(named name: String) throws(DockSetError) -> DockSet? {
        let name = name.trimmingCharacters(in: .whitespaces)
        if name.caseInsensitiveCompare(DockSet.all) == .orderedSame { return nil }
        guard let set = sets.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame || $0.id == name }) else { throw .missing(name, docks) }
        return set
    }

    /// Shows the dock `name`: All, or a set. The apps are never quit or hidden: a set only picks what the dock shows.
    public mutating func show(_ name: String) throws(DockSetError) { pick(try dock(named: name)?.id) }

    /// A dock picked by hand, by its set's id (nil is All): the new default, or on a workspace with a dock of its own the
    /// one shown until that workspace is left.
    public mutating func pick(_ id: String?) { if here == nil { active = id } else { here = Here(id: id) } }

    /// The dock after the shown one, All after the last.
    public mutating func showNext() {
        let at = shownIndex.map { $0 + 1 } ?? 0
        pick(at < sets.count ? sets[at].id : nil)
    }

    /// A new dock, shown at once: from `apps` (a dock's pins and dividers in their order, as `arranged` shows them) with
    /// that dock's own widgets (`dock`, the shown one when not named), or empty (Finder alone) when nil.
    @discardableResult
    public mutating func makeSet(_ name: String, from apps: [DockApp]?, of dock: Here? = nil) throws(DockSetError) -> DockSet {
        let name = try unused(name)
        let pins = (apps ?? []).filter { $0.pinned && !$0.divider && $0.key != DockPins.finder.key }
            .compactMap { app in app.url.map { DockPin(bundleID: app.bundleID, url: $0, name: app.name) } }
        var set = DockSet(id: String(UUID().uuidString.prefix(8)).lowercased(), name: name, pins: pins,
                          dividers: (apps ?? []).filter(\.divider).compactMap { DockDivider.id(of: $0.key) },
                          order: (apps ?? []).filter(\.pinned).map(\.key))
        let source = dock.map { dock in sets.first { $0.id == dock.id } } ?? shown
        if apps != nil { set.widgets = source?.widgets }
        sets.append(set)
        pick(set.id)
        return set
    }

    public mutating func renameSet(_ name: String, to new: String) throws(DockSetError) {
        guard let set = try dock(named: name) else { throw .all }
        let new = try unused(new, besides: set.id)
        if let i = sets.firstIndex(where: { $0.id == set.id }) { sets[i].name = new }
    }

    /// Deletes a set, its workspaces with it; All stays. Deleting the default makes All the default.
    public mutating func deleteSet(_ name: String) throws(DockSetError) {
        guard let set = try dock(named: name) else { throw .all }
        sets.removeAll { $0.id == set.id }
        if active == set.id { active = nil }
        if here?.id == set.id { here = nil }
        byWorkspace = byWorkspace.filter { $0.value != set.id }
    }

    // MARK: Docks by workspace

    /// The dock `workspace` has for its own; nil when it shows the one on all workspaces.
    public func tied(_ workspace: String?) -> Here? {
        guard let id = workspace.flatMap({ byWorkspace[$0] }) else { return nil }
        if id == DockSet.allID { return Here(id: nil) }
        return sets.contains { $0.id == id } ? Here(id: id) : nil
    }

    /// The workspaces picked for the dock `id` (nil is All), in order; none while it is the one on all workspaces, which
    /// keeps them for when it gives that up.
    public func workspaces(of id: String?) -> [String] {
        id == active ? [] : byWorkspace.filter { $0.value == DockSet.key(id) }.keys.sorted()
    }

    /// Gives the dock `id` (nil is All) these workspaces and no others, each taken from the dock that had it. All workspaces
    /// or numbers, never both: the dock on all workspaces leaves them to All, and All keeps them until another takes over.
    public mutating func tie(_ id: String?, to workspaces: [String]) throws(DockSetError) {
        if id == active, !workspaces.isEmpty {
            guard id != nil else { throw .everywhere }
            active = nil
        }
        byWorkspace = byWorkspace.filter { $0.value != DockSet.key(id) }
        for workspace in workspaces { byWorkspace[workspace] = DockSet.key(id) }
    }

    /// On a workspace whose own dock, or the one picked over it, is `dock`; nil shows the one on all workspaces.
    public func standing(_ dock: Here?) -> DockSettings {
        var copy = self
        copy.here = dock
        return copy
    }

    /// What is saved: all but the dock a workspace shows for now.
    public var saved: DockSettings { standing(nil) }

    /// The pins a workspace switch can show, in `dock` (the macOS Dock's): the default's and each tied one's, each once;
    /// none while no workspace has a dock.
    public func pinsByWorkspace(_ dock: [DockPin]) -> [DockPin] {
        guard !byWorkspace.isEmpty else { return [] }
        var seen: Set<String> = []
        return reachable([]).flatMap { $0.pinned(dock) }.filter { seen.insert($0.key).inserted }
    }

    /// The widgets a workspace switch can show: the default's, each tied dock's and the `picked` ones', each once. Their
    /// readers are held together, so a switch starts none.
    public func widgetsByWorkspace(picked: [Here]) -> [DockSlot] {
        var seen: Set<DockSlot> = []
        return reachable(picked).flatMap(\.widgets).filter { seen.insert($0).inserted }
    }

    /// The docks a workspace switch can bring, each as it shows: the one on all workspaces, each tied one, the `picked`.
    private func reachable(_ picked: [Here]) -> [DockSettings] {
        let ids = Set(byWorkspace.values).union(picked.map { DockSet.key($0.id) })
        return [standing(nil)] + everyDock.filter { ids.contains(DockSet.key($0?.id)) }.map { showing($0?.id) }
    }

    /// `name` trimmed, when no other dock has it.
    private func unused(_ name: String, besides id: String? = nil) throws(DockSetError) -> String {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { throw .empty }
        guard name.caseInsensitiveCompare(DockSet.all) != .orderedSame else { throw .all }
        guard !sets.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { throw .taken(name) }
        return name
    }

    /// A widget's side of the apps: left or right (the top bar's sides; never the centre, which is the apps').
    public func side(_ widget: DockSlot) -> TopBarSide { left.contains(widget) ? .left : .right }

    public func widgets(on side: TopBarSide) -> [DockSlot] { widgets.filter { self.side($0) == side } }

    /// Moves `widget` to `side`; the centre is the apps', so it reads as right.
    public mutating func move(_ widget: DockSlot, to side: TopBarSide) {
        left.removeAll { $0 == widget }
        if side == .left { left.append(widget) }
    }

    /// A widget's drop (spec drag-reorder): on `side`, before the widget now at `index` of that side's others, or last
    /// there past the end. The one order and the left set both change, so the Dock page lists the same order.
    public mutating func place(_ widget: DockSlot, on side: TopBarSide, at index: Int) {
        guard widgets.contains(widget) else { return }
        move(widget, to: side)
        let others = widgets(on: side == .left ? .left : .right).filter { $0 != widget }
        widgets.removeAll { $0 == widget }
        let index = max(index, 0)
        if index < others.count, let at = widgets.firstIndex(of: others[index]) { widgets.insert(widget, at: at) }
        else if let last = others.last, let at = widgets.firstIndex(of: last) { widgets.insert(widget, at: at + 1) }
        else { widgets.append(widget) }
    }

    /// Turns `widget` on, at `index` in the order (the end when nil or past it).
    public mutating func add(_ widget: DockSlot, at index: Int? = nil) throws(DockWidgetError) {
        guard !widgets.contains(widget) else { throw .already(widget.name) }
        widgets.insert(widget, at: min(max(index ?? widgets.count, 0), widgets.count))
    }

    public mutating func remove(_ widget: DockSlot) throws(DockWidgetError) {
        guard let index = widgets.firstIndex(of: widget) else { throw .missing(widget.name) }
        widgets.remove(at: index)
        left.removeAll { $0 == widget }
    }

    /// Moves an on widget `by` places along the order (negative: toward the icons), held to the ends.
    public mutating func move(_ widget: DockSlot, by: Int) {
        guard let from = widgets.firstIndex(of: widget) else { return }
        let to = min(max(from + by, 0), widgets.count - 1)
        guard to != from else { return }
        widgets.remove(at: from)
        widgets.insert(widget, at: to)
    }
}

/// A named dock (Sven, 2026-12-08: "have different docks i can choose from, for example work dock with work apps, all
/// dock"): its own pins (Finder first, as in every dock), dividers and order, by a stable id so a bind to it outlives a
/// rename. The running apps it does not keep show after its own, as in All: a set only picks what the dock shows.
public struct DockSet: Codable, Equatable, Sendable {
    /// The dock every Pilot had before the sets: the macOS Dock's pins with Pilot's own changes.
    public static let all = "All"
    /// Its id, where a set's would stand.
    public static let allID = "all"
    /// A dock's id as a word, where nil (All) needs one: allID.
    public static func key(_ id: String?) -> String { id ?? allID }

    public let id: String
    public var name: String
    public var pins: [DockPin]
    public var dividers: [String]
    public var order: [String]
    /// Its own widgets; nil shows All's.
    public var widgets: DockWidgetList?

    public init(id: String, name: String, pins: [DockPin] = [], dividers: [String] = [], order: [String] = []) {
        self.id = id; self.name = name; self.pins = pins; self.dividers = dividers; self.order = order
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        pins = (try? c.decodeIfPresent([DockPin].self, forKey: .pins)) ?? []
        dividers = (try? c.decodeIfPresent([String].self, forKey: .dividers)) ?? []
        order = (try? c.decodeIfPresent([String].self, forKey: .order)) ?? []
        widgets = (try? c.decodeIfPresent(DockWidgetList.self, forKey: .widgets)) ?? nil
    }
}

/// A dock's widgets in order, and the ones of them left of the apps.
public struct DockWidgetList: Codable, Equatable, Sendable {
    public var on: [DockSlot]
    public var left: [DockSlot]

    public init(on: [DockSlot], left: [DockSlot] = []) { self.on = on; self.left = left }

    /// Read as names, so a widget this Pilot does not know drops out alone.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        on = DockSlot.migrated(try c.decode([String].self, forKey: .on))
        left = ((try? c.decodeIfPresent([String].self, forKey: .left)) ?? []).compactMap(DockSlot.init(name:))
    }
}

public enum DockSetError: Error, Equatable, CustomStringConvertible {
    case empty, all, everywhere, taken(String), missing(String, [String])

    public var description: String {
        switch self {
        case .empty: "a dock needs a name"
        case .all: "All is the dock of every pin: it keeps its name and stays"
        case .everywhere: "All is on all workspaces: put another dock on them first, then give All its own"
        case .taken(let name): "there is a dock named \(name) already"
        case .missing(let name, let docks): "no dock \(name): " + docks.joined(separator: ", ")
        }
    }
}

public enum DockWidgetError: Error, Equatable, CustomStringConvertible {
    case unknown(String), already(String), missing(String)

    public var description: String {
        switch self {
        case .unknown(let name): "\(name) is no dock widget: " + DockWidget.allCases.map(\.rawValue).joined(separator: ", ") + ", or extension:<id> for an installed extension with a menu bar item"
        case .already(let name): "\(name) is in the dock already"
        case .missing(let name): "\(name) is not in the dock"
        }
    }
}

public typealias DockAutohide = MenuBarAutohide

/// The macOS Dock's reveal delay, its own `autohide-delay` default in seconds; nil while the key is absent (macOS's own
/// delay). Auto-hide alone still slides the Dock up as the pointer touches the screen's foot, over Pilot's pill (Sven on
/// build 2454: his delay was 0, so it rose at once); a delay of `DockSwitch.hiddenDelay` keeps it down. A protocol so
/// tests and the sandbox never touch the real one.
public protocol DockRevealDelay: Sendable {
    func read() async throws -> Double?
    /// Writes `seconds` (nil removes the key), then has the Dock take it.
    func write(_ seconds: Double?) async throws
}

/// The real one: `defaults` in a child process, then `killall Dock`, since the Dock reads its delay only as it starts
/// (launchd starts it again at once). Refuses in a test process, as SystemEventsAutohide does.
public struct DefaultsDockDelay: DockRevealDelay {
    public init() {}

    public func read() async throws -> Double? {
        guard !SystemEventsAutohide.inTestProcess else { throw SystemEventsAutohide.Refused() }
        do {
            let out = try await ChildProcess.run("/usr/bin/defaults", ["read", "com.apple.dock", "autohide-delay"], timeout: .seconds(10))
            return Double(out.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch let failure as ChildProcess.Failure where failure.message.contains("does not exist") { return nil }
    }

    public func write(_ seconds: Double?) async throws {
        guard !SystemEventsAutohide.inTestProcess else { throw SystemEventsAutohide.Refused() }
        let args = seconds.map { ["write", "com.apple.dock", "autohide-delay", "-float", String($0)] } ?? ["delete", "com.apple.dock", "autohide-delay"]
        _ = try await ChildProcess.run("/usr/bin/defaults", args, timeout: .seconds(10))
        _ = try await ChildProcess.run("/usr/bin/killall", ["Dock"], timeout: .seconds(10))
    }
}

public enum DockError: Error, CustomStringConvertible {
    case autohide(any Error)
    case delay(any Error)
    case room(any Error)

    public var description: String {
        switch self {
        case .autohide(let e): "The macOS Dock's hiding was not changed (System Events: \(e)); allow Pilot under Privacy & Security › Automation"
        case .delay(let e): "The macOS Dock's reveal delay was not changed: \(e)"
        case .room(let e): "The tiler's room for the dock was not set: \(e)"
        }
    }
}

/// The dock's switch, as the top bar's (TopBarSwitch): on saves the Dock's auto-hide and reveal delay, makes room in
/// Pilot's block, turns auto-hide on, then sets the delay to `hiddenDelay` so the Dock never rises at the screen's foot;
/// off clears the room, then puts both back. Each step that fails undoes the ones before it, so the switch is fully on
/// or as it was. Quitting puts both back and keeps the switch on, so the next launch hides the Dock again (`resumed`).
public struct DockSwitch: Codable, Equatable, Sendable {
    public var isOn: Bool
    /// The Dock's auto-hide as Sven had it, put back by off and by quitting.
    public var savedAutohide: Bool?
    /// The Dock's reveal delay as Sven had it (nil: the key was absent), put back while `delaySaved`. Both optional, so a
    /// switch saved before the delay decodes with none saved.
    public var savedDelay: Double?
    public var delaySaved: Bool?

    public init(isOn: Bool, savedAutohide: Bool?, savedDelay: Double? = nil, delaySaved: Bool? = nil) {
        self.isOn = isOn; self.savedAutohide = savedAutohide; self.savedDelay = savedDelay; self.delaySaved = delaySaved
    }

    public static let off = DockSwitch(isOn: false, savedAutohide: nil)
    /// Seconds the pointer must rest at the screen's foot before the hidden Dock rises: past any real wait.
    public static let hiddenDelay = 1000.0

    public typealias WriteRoom = @Sendable ([PilotBlock.BarInset]) async throws -> Void

    public func switchedOn(_ room: [PilotBlock.BarInset], autohide: any DockAutohide, delay: any DockRevealDelay,
                           writeRoom: WriteRoom) async throws(DockError) -> DockSwitch {
        guard !isOn else { return self }
        let found: Bool, foundDelay: Double?
        do { found = try await autohide.isHidden() } catch { throw .autohide(error) }
        do { foundDelay = try await delay.read() } catch { throw .delay(error) }
        do { try await writeRoom(room) } catch { throw .room(error) }
        do { try await autohide.setHidden(true) } catch {
            try? await writeRoom([])
            throw .autohide(error)
        }
        // Each write restarts the Dock: none when it is at the hidden delay already.
        do { if foundDelay != Self.hiddenDelay { try await delay.write(Self.hiddenDelay) } } catch {
            try? await autohide.setHidden(found)
            try? await writeRoom([])
            throw .delay(error)
        }
        return DockSwitch(isOn: true, savedAutohide: found, savedDelay: foundDelay, delaySaved: true)
    }

    /// `room` is the one kept now, written back when the Dock refuses to come back.
    public func switchedOff(room: [PilotBlock.BarInset], autohide: any DockAutohide, delay: any DockRevealDelay,
                            writeRoom: WriteRoom) async throws(DockError) -> DockSwitch {
        guard isOn else { return self }
        do { try await writeRoom([]) } catch { throw .room(error) }
        do { try await restore(autohide: autohide, delay: delay) } catch {
            try? await autohide.setHidden(true)
            try? await writeRoom(room)
            throw error
        }
        return .off
    }

    /// At launch with the switch on: the Dock's auto-hide now is Sven's when it is off (a clean quit put his back, and he may
    /// have changed it since); on, it is the one a crash left or his own, and the saved value stands. The delay likewise:
    /// any value but `hiddenDelay` is his. Then both are set again.
    public func resumed(autohide: any DockAutohide, delay: any DockRevealDelay) async throws(DockError) -> DockSwitch {
        guard isOn else { return self }
        var next = self
        do {
            let now = try await autohide.isHidden()
            if !now { try await autohide.setHidden(true) }
            next.savedAutohide = now ? savedAutohide ?? true : false
        } catch { throw .autohide(error) }
        do {
            let now = try await delay.read()
            if now != Self.hiddenDelay {
                (next.savedDelay, next.delaySaved) = (now, true)
                try await delay.write(Self.hiddenDelay)
            } else if delaySaved != true {
                // Found at the hidden delay with none saved: a Pilot from before the delay never set it, so macOS's own.
                (next.savedDelay, next.delaySaved) = (nil, true)
            }
        } catch { throw .delay(error) }
        return next
    }

    /// Quitting with the switch on: the saved auto-hide and delay go back; the switch stays on for the next launch.
    public func restoredForQuit(autohide: any DockAutohide, delay: any DockRevealDelay) async throws(DockError) {
        guard isOn else { return }
        try await restore(autohide: autohide, delay: delay)
    }

    /// Sven's auto-hide, then his delay, put back.
    private func restore(autohide: any DockAutohide, delay: any DockRevealDelay) async throws(DockError) {
        do { try await autohide.setHidden(savedAutohide ?? false) } catch { throw .autohide(error) }
        guard delaySaved == true, savedDelay != Self.hiddenDelay else { return }
        do { try await delay.write(savedDelay) } catch { throw .delay(error) }
    }
}

/// How the dock's icons fit its screen (design round 2, look A): at their size while the row fits, smaller down to
/// `smallest` when it does not, then at `smallest` in a row that scrolls. The pill is never wider than `available`, so
/// nothing is cut.
public struct DockFit: Equatable, Sendable {
    public static let smallest = 32.0
    public let icon: Double
    public let scrolls: Bool

    public init(icon: Double, scrolls: Bool) { self.icon = icon; self.scrolls = scrolls }

    /// `fixed` is what the pill spends besides its icons (its ends, the hairline, the widgets); `gapRatio` the gap as a
    /// share of an icon.
    public static func fit(apps: Int, icon: Double, gapRatio: Double, fixed: Double, available: Double, smallest: Double = DockFit.smallest) -> DockFit {
        guard apps > 0 else { return DockFit(icon: icon, scrolls: false) }
        let n = Double(apps), fitted = ((available - fixed) / (n + (n - 1) * gapRatio)).rounded(.down)
        if fitted >= icon { return DockFit(icon: icon, scrolls: false) }
        if fitted >= smallest { return DockFit(icon: fitted, scrolls: false) }
        return DockFit(icon: smallest, scrolls: true)
    }
}
