import Foundation
import PilotCore

extension ControlVerbs {
    /// The dock (spec pilot-dock): `pilot dock` reads its switch, size, room and icons (the pins read from the macOS Dock,
    /// never written, then the running apps); `pilot dock widgets` what each widget shows now, from its real reader;
    /// `dock-widgets` lists, adds (at a place) and removes its widgets, any of round 3's eleven (DockWidget) or an installed
    /// extension's top bar item (`extension:<id>`, round 4); `pilot dock stats` picks what System stats shows.
    func registerDock(_ dock: @escaping @Sendable @MainActor () -> DockController? = { Engine.shared?.dock },
                      windows: @escaping @Sendable @MainActor () -> [AeroWindow] = { Engine.shared?.observers.tiler.windows ?? [] },
                      desktop: @escaping @Sendable @MainActor () -> DesktopLists? = { .live }) {
        func rows(_ widgets: [DockSlot]) -> JSONValue {
            // An extension's title from its manifest, read once, as the bar may not have listed it yet.
            let titles = widgets.contains { $0.widget == nil } ? Dictionary(DockWidgetSources.barExtensions().map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a }) : [:]
            return .array(widgets.map { slot in
                .object(["item": .string(slot.name), "title": .string(slot.extensionID.flatMap { titles[$0] } ?? DockWidgetView.title(slot)),
                         "reads": .string(slot.reads)])
            })
        }
        /// A built-in widget, or an installed extension with a top bar item that none of them reads.
        func widget(_ name: String) throws(ControlError) -> DockSlot {
            guard let found = DockSlot(name: name) else { throw ControlError(.badValue, DockWidgetError.unknown(name).description) }
            if case .extensionItem(let id) = found, !DockWidgetSources.barExtensions().contains(where: { $0.id == id }) {
                throw ControlError(.badValue, "no installed extension \(id) with a top bar item; pilot dock widgets lists the ones there are")
            }
            return found
        }
        let up = { () throws(ControlError) -> DockController in
            guard let dock = dock() else { throw ControlError(.notReady, "Pilot's dock is not up yet; ask again in a moment") }
            return dock
        }
        /// The dock `--dock` names, by its set's id (nil is All); the one shown without it.
        @MainActor func picked(_ args: ControlArguments, _ dock: DockController) throws(ControlError) -> String? {
            guard args.has("dock") else { return dock.settings.shown?.id }
            let name = try args.required("dock")
            do throws(DockSetError) { return try dock.settings.dock(named: name)?.id } catch { throw ControlError(.badValue, error.description) }
        }
        register(ControlVerb("dock", help: "Pilot's dock: its switch (dock.on), whether its screen is on a fullscreen app's Space now (fullscreen) and the dock is out of sight for it (covered, the visualizer off too), style (dock.style), size (dock.size), magnification (dock.magnify), the auto-hide and reveal delay it saved from the macOS Dock, the room the tiler keeps for it, its widgets, and its icons: the macOS Dock's pins (read, never written) less the ones taken out of Pilot's dock, then the ones kept in it, then the running apps, each with its windows and what a click does. menu lists an app's right-click menu, Move to workspace's workspaces while Tiling is on (✓ where its windows are); workspace is that item's pick, its windows sent to --to (handed over from a workspace whose preset holds it, as pilot workspace move does, the rest moved by id); keep and unpin are its Keep in Dock and Remove from Dock, on Pilot's own pins alone; widget <app> [none|box|rectangle] reads or sets its Widget pick, the small box or rectangle in its icon's place, which shows the icon while there is nothing to tell (Calendar's next event or the date, Music's or Spotify's track, Weather's reading), one per app on every dock, and says what it shows now (each app lists its widget); takenOut names the Dock's pins taken out, which keep brings back. widgets says what each widget shows now (its faces, its timeline, or Set up and why), read from its own reader: the extensions' bar answers, Pilot's timer, the system readings System stats picks, the battery or the power the Mac draws, Calendar (read, never asked), and under fromExtensions the installed extensions with a top bar item that could go in (pilot add dock-widgets --item extension:<id>). stats picks System stats' readings, any the top bar's stats items read; with none it reads them. option reads or sets a widget's own choice (round 5): stats, top-apps (cpu memory), battery-look (text ring gauge dots), battery-devices (on off), clock-look (digital flip analog), zones (up to three time zone ids), sun (on off), toggles (wifi bluetooth dnd mic output), dnd-shortcut (a Shortcut's name), stacks (downloads captures recent). side reads or sets a widget's side of the apps, left or right (the right by default); visualizer reads what the visualizer does now (dock.visualizer, off by default): whether the output device runs, what the now-playing reader says, the gate, the tap, whether the bars move or lie flat, and the bars nearest the pill, after waiting the seconds given (up to 10); placement (dock.placement, attached or floating) and tint (dock.tint, off or theme) are settings; stopwatch starts, pauses or resets Pilot's own stopwatch; files lists what a Recent files stack shows. move is a drag's drop (spec drag-reorder): an app to a place among the apps (its own run, the pins or the running apps, never before Finder), saved as Pilot's own order, the macOS Dock's never written; a widget to a place on a side. divider add puts a divider (a thin line that opens nothing) after --after's pin, else last among the pins, as an app's right-click Add divider does; divider remove takes one out by its name, divider:<n>, as the apps list it (divider true); move moves one as it does an app. set shows a dock by its name: All (the macOS Dock's pins with Pilot's own changes, as before) or a set, a named dock with its own pins, dividers and order (set names the one shown); the running apps a dock does not keep still show after its pins, as running apps do, and switching never quits or hides an app. sets lists every dock with its pins and its action (Next dock is dock.nextSet; Show dock is dock.set:<id>, all for All; none has a key until bound); sets new makes one from the dock shown (or the one --dock names), or with --empty Finder alone, and shows it; sets rename and delete change one (All stays). sets workspaces gives a dock its workspaces (--to 2 or 2,3, or none), each taken from the dock that had it: it shows on the monitor one of them is on, and every other workspace shows the one dock on all workspaces (default, allWorkspaces), which sets everywhere <name> picks, taking it from the one before, as a dock picked by hand on such a workspace does. A dock is on all workspaces or on numbers, never both: the one on all workspaces keeps its numbers for when it gives that up, and numbers given to it put All back on all workspaces. Every monitor has a dock, the one of the workspace on that monitor; screens lists each with its workspace, its dock and whether it is out of sight for a fullscreen Space. A dock shown with set on a workspace that has its own stays until no monitor shows that workspace. sets lists each dock's workspaces and the default, and workspace is the focused one (null while Tiling is off). Each dock keeps its own widgets too, All's until one is changed on it; sets widgets <name> --shared gives it All's again, and sets says which have their own (ownWidgets). keep, unpin, move, divider, side and the reads act on the dock shown, or with --dock <name> on that dock, shown or not (reads says which); keep takes any app on this Mac. Style and magnification are dock.style and dock.magnify.",
                             usage: "pilot dock | pilot dock widgets | pilot dock option [<name> [<value>…]] | pilot dock stats [cpu gpu ram disk sensors network battery bluetooth] | pilot dock side <widget> [left|right] | pilot dock visualizer [<seconds>] | pilot dock stopwatch [start|pause|reset] | pilot dock files <stack> | pilot dock menu <app> | pilot dock widget <app> [none|box|rectangle] | pilot dock workspace <app> --to <n> | pilot dock keep <app> [--dock <name>] | pilot dock unpin <app> [--dock <name>] | pilot dock move <app> --index <n> | pilot dock move <widget> [--side left|right] --index <n> | pilot dock divider add [--after <app>] | pilot dock divider remove <divider:n> | pilot dock set <name> | pilot dock sets [new <name> [--empty] | rename <name> --to <new> | delete <name> | workspaces <name> --to <n>[,<n>]|none | everywhere <name> | widgets <name> --shared]   (<app>: a bundle id or a name; --dock <name> on a read, side, move or divider too: that dock, shown or not)") { call throws(ControlError) in
            // Read for the answer alone: the pill keeps what it shows.
            let dock = try up(), args = call.arguments(), dockPins = dock.readPins(), byApp = Dictionary(grouping: windows(), by: \.bundleId)
            // The dock --dock names, else the one shown: what is read and edited below, shown or not.
            let id = try picked(args, dock)
            let now = { dock.settings.showing(id) }
            @MainActor func edit<T>(_ change: (inout DockSettings) -> T) -> T { dock.settings.on(id, change) }
            // While on, the running apps the pill draws (the ones it follows); off, read now. In Pilot's order as it is.
            let list = { DockController.apps(now(), pins: now().pinned(dockPins), running: dock.isOn ? dock.running : DockController.runningApps(), byApp: byApp, front: nil) }
            let apps = list()
            func app(_ name: String, in apps: [DockApp]) -> DockApp? { apps.first { $0.bundleID == name || $0.name.caseInsensitiveCompare(name) == .orderedSame } }
            /// The Dock's pins taken out of Pilot's dock, as the Dock page lists them to keep again.
            let takenOut = { JSONValue.array(now().taken(dockPins).map { .string($0.name) }) }
            let sides = { () -> JSONValue in
                .object(["left": .array(now().widgets(on: .left).map { .string($0.name) }),
                         "right": .array(now().widgets(on: .right).map { .string($0.name) })])
            }
            if args.positional.first == "widgets" {
                // And what else could go in: each installed extension with a top bar item no widget reads, not in the dock yet.
                let more = DockWidgetSources.barExtensions().map { DockSlot.extensionItem($0.id) }.filter { !now().widgets.contains($0) }
                return .object(["widgets": await Self.widgetFaces(now().widgets, options: dock.settings.options, showing: dock.isOn),
                                "fromExtensions": .array(more.map { .string($0.name) })])
            }
            if args.positional.first == "option" || args.positional.first == "stats" {
                // pilot dock option [name [value…]]: the widgets' own choices, read, or one set; `dock stats …` is
                // `dock option stats …`.
                let words = args.positional.first == "stats" ? ["stats"] + args.positional.dropFirst() : Array(args.positional.dropFirst())
                if let name = words.first, words.count > 1 {
                    do throws(DockOptionError) { try dock.settings.options.set(name, Array(words.dropFirst())) } catch { throw ControlError(.badValue, error.description) }
                }
                let named = dock.settings.options.named.filter { words.first == nil || $0.0 == words.first }
                guard !named.isEmpty else { throw ControlError(.badValue, DockOptionError.unknown(words[0]).description) }
                return .object(Dictionary(uniqueKeysWithValues: named.map { ($0.0, JSONValue.string($0.1)) }))
            }
            if args.positional.first == "side" {
                // pilot dock side <widget> [left|right]: a widget's side of the apps, read or set.
                let slot = try widget(try args.word(1, "widget"))
                guard now().widgets.contains(slot) else { throw ControlError(.badValue, "\(slot.name) is not in the dock") }
                if let word = args.positional.dropFirst(2).first {
                    guard let side = TopBarSide(rawValue: word), side != .centre else { throw ControlError(.badValue, "a side is left or right, not \(word)") }
                    edit { $0.move(slot, to: side) }
                }
                return sides()
            }
            if args.positional.first == "visualizer" {
                // pilot dock visualizer [<seconds>]: what the visualizer does now (rice round), read after waiting up to 10 s,
                // so its frames can be seen to move: the gate's two inputs, the tap, the bars nearest the pill.
                if let word = args.positional.dropFirst().first {
                    guard let seconds = Double(word), seconds >= 0 else { throw ControlError(.badValue, "pilot dock visualizer [<seconds to wait, up to 10>]") }
                    try? await Task.sleep(for: .seconds(min(seconds, 10)))
                }
                return .object(dock.visualizer.report)
            }
            if args.positional.first == "stopwatch" {
                // pilot dock stopwatch [start|pause|reset]: Pilot's own stopwatch, nothing on the Mac.
                let extras = DockExtras.shared, now = Date()
                switch args.positional.dropFirst().first {
                case nil: break
                case "start": extras.stopwatch.start(now)
                case "pause": extras.stopwatch.pause(now)
                case "reset": extras.stopwatch.reset()
                case let other?: throw ControlError(.badValue, "pilot dock stopwatch start|pause|reset, not \(other)")
                }
                return .object(["running": .bool(extras.stopwatch.running), "shows": .string(DockFaces.stopwatch(extras.stopwatch, now: now).words)])
            }
            if args.positional.first == "files" {
                // pilot dock files <stack>: what a Recent files stack's panel lists, newest first.
                let word = try args.word(1, "stack: " + DockStack.allCases.map(\.rawValue).joined(separator: ", "))
                guard let stack = DockStack(rawValue: word) else { throw ControlError(.badValue, "\(word) is no stack: " + DockStack.allCases.map(\.rawValue).joined(separator: ", ")) }
                let extras = DockExtras.shared
                extras.readFiles([stack])
                for _ in 0..<30 where extras.files[stack] == nil { try? await Task.sleep(for: .milliseconds(100)) }
                return .array((extras.files[stack] ?? []).map { .object(["name": .string($0.name), "folder": .string($0.url.deletingLastPathComponent().lastPathComponent)]) })
            }
            if args.positional.first == "set" || args.positional.first == "sets" {
                // pilot dock set <name>: show a dock (DockSet); pilot dock sets [new <name> [--empty] | rename <name> --to <new> |
                // delete <name> | workspaces <name> --to <n>[,<n>]|none | widgets <name> --shared]: list them, or make one (from
                // the dock shown, or Finder alone), rename or delete one, give one its workspaces, all of them (everywhere), or
                // All's widgets again.
                let docks = { () -> JSONValue in
                    .array(dock.settings.everyDock.map { set in
                        let pins = dock.settings.pinned(dockPins, of: set).map { JSONValue.string($0.name) }
                        let widgets = dock.settings.showing(set?.id).widgets.map { JSONValue.string($0.name) }
                        let workspaces = dock.settings.workspaces(of: set?.id).map(JSONValue.string)
                        var row: [String: JSONValue] = ["name": .string(set?.name ?? DockSet.all), "shown": .bool(dock.settings.shown?.id == set?.id)]
                        row["pins"] = .array(pins)
                        row["dividers"] = .number(Double((set?.dividers ?? dock.settings.dividers).count))
                        row["widgets"] = .array(widgets)
                        row["ownWidgets"] = .bool(set?.widgets != nil)
                        row["workspaces"] = .array(workspaces)
                        row["allWorkspaces"] = .bool(dock.settings.active == set?.id)
                        row["action"] = .string(DockActions.showPrefix + DockSet.key(set?.id))
                        return .object(row)
                    })
                }
                let words = args.positional.dropFirst(), name = words.dropFirst().joined(separator: " ")
                let sub = args.positional.first == "set" ? "show" : words.first ?? "list"
                guard ["show", "list", "new", "rename", "delete", "workspaces", "widgets", "everywhere"].contains(sub) else {
                    throw ControlError(.badRequest, "pilot dock sets [new <name> [--empty] | rename <name> --to <new> | delete <name> | workspaces <name> --to <n>[,<n>]|none | everywhere <name> | widgets <name> --shared], not \(sub)")
                }
                if sub == "widgets", !args.has("shared") { throw ControlError(.badRequest, "pilot dock sets widgets <name> --shared: All's widgets again; pilot add dock-widgets --item <widget> --dock <name> gives a dock its own") }
                let to = ["rename", "workspaces"].contains(sub) ? try args.required("to") : ""
                var workspaces: [String] = []
                if sub == "workspaces" {
                    guard let lists = desktop() else { throw ControlError(.notReady, "Pilot's workspaces are not loaded yet; ask again in a moment") }
                    for word in SettingsSchema.words(to, lowercased: false) { workspaces.append(try lists.workspace(word)) }
                }
                do throws(DockSetError) {
                    switch sub {
                    case "show": try dock.settings.show(words.joined(separator: " "))
                    // --empty before the name takes its first word as a value: that word is the name's.
                    case "new": try dock.settings.makeSet(([name] + [args.value("empty")].compactMap { $0 }).joined(separator: " "),
                                                          from: args.has("empty") ? nil : list().filter(\.pinned), of: .init(id: id))
                    case "rename": try dock.settings.renameSet(name, to: to)
                    case "delete": try dock.settings.deleteSet(name)
                    case "workspaces": try dock.settings.tie(dock.settings.dock(named: name)?.id, to: workspaces)
                    case "everywhere": dock.settings.active = try dock.settings.dock(named: name)?.id
                    // --shared before the name takes its first word as a value: that word is the name's.
                    case "widgets":
                        let set = try dock.settings.dock(named: ([name] + [args.value("shared")].compactMap { $0 }).joined(separator: " "))
                        dock.settings.on(set?.id) { $0.shareWidgets() }
                    default: break
                    }
                } catch { throw ControlError(.badValue, error.description) }
                return .object(["shown": .string(dock.settings.shownName), "default": .string(dock.settings.saved.shownName),
                                "workspace": desktop()?.tiler.focused.map(JSONValue.string) ?? .null, "docks": docks()])
            }
            if args.positional.first == "divider" {
                // pilot dock divider add [--after <app>] | remove <divider:n>: the right-click menus' Add divider and Remove
                // divider; a divider moves as an app does (move divider:<n> --index <n>).
                switch args.positional.dropFirst().first {
                case "add":
                    let after = try args.value("after").map { name throws(ControlError) -> DockApp in
                        guard let found = app(name, in: apps) else { throw ControlError(.badValue, "no app \(name) in the dock: a pin or a running app, by bundle id or name") }
                        return found
                    }
                    let key = edit { $0.addDivider(after: after?.key, among: apps) }
                    return .object(["added": .string(key), "apps": .array(list().map { .string($0.name) })])
                case "remove":
                    let key = try args.word(2, "divider, as pilot dock lists it (divider:1)")
                    guard edit({ $0.removeDivider(key) }) else { throw ControlError(.badValue, "no divider \(key) in the dock; pilot dock lists them as divider:<n>") }
                    return .object(["removed": .string(key), "apps": .array(list().map { .string($0.name) })])
                default: throw ControlError(.badRequest, "pilot dock divider add [--after <app>] | pilot dock divider remove <divider:n>")
                }
            }
            if args.positional.first == "move" {
                // pilot dock move <app> --index <n> | <widget> [--side left|right] --index <n>: what a drag's drop does
                // (spec drag-reorder), through the same moves.
                let name = try args.word(1, "app or widget"), index = try Self.index(args.value("index"))
                let app = app(name, in: apps)
                // An app and a widget may share a name (Weather): --side, or no app by it, makes it the widget.
                if app == nil || args.value("side") != nil {
                    let slot = try widget(name)
                    guard now().widgets.contains(slot) else { throw ControlError(.badValue, "\(slot.name) is not in the dock") }
                    let side = try Self.side(args.value("side")) ?? now().side(slot)
                    guard side != .centre else { throw ControlError(.badValue, "a widget's side is left or right; the centre is the apps'") }
                    edit { $0.place(slot, on: side, at: index ?? .max) }
                    return sides()
                }
                guard let app else {
                    throw ControlError(.badValue, "no app or widget \(name) in the dock: a pin or a running app by bundle id or name, or a widget pilot list dock-widgets lists")
                }
                guard let index else { throw ControlError(.badRequest, "pilot dock move <app> --index <n>, its place from 0 as pilot dock lists the apps") }
                guard let reach = DockSettings.reach(of: app.key, in: apps) else { throw ControlError(.badValue, "Finder stays first, as in the Dock") }
                edit { $0.moveApp(app.key, to: index, among: apps) }
                return .object(["apps": .array(list().map { .string($0.name) }), "order": .array(now().shownOrder.map(JSONValue.string)),
                                "reach": .string("\(reach.lowerBound)...\(reach.upperBound)")])
            }
            if let sub = args.positional.first {
                let name = try args.word(1, "app")
                // A pin taken out of Pilot's dock is still the macOS Dock's, so keep finds it.
                let taken = dockPins.map { DockApp(bundleID: $0.bundleID, url: $0.url, name: $0.name, pinned: false, pid: nil, windows: 0, front: false) }
                guard let app = app(name, in: apps + taken) ?? (sub == "keep" ? Self.installed(name) : nil) else {
                    throw ControlError(.badValue, sub == "keep" ? "no app \(name) on this Mac, by bundle id or name" : "no app \(name) in the dock: a pin or a running app, by bundle id or name")
                }
                switch sub {
                case "menu":
                    let sections = DockMenuItem.menu(app, windows: app.bundleID.flatMap { byApp[$0] } ?? [],
                                                     workspaces: desktop()?.tiler.workspacesWhileTiling ?? [], docks: dock.settings.docks, shown: dock.settings.shownName,
                                                     widget: Self.widgetKind(app, now()).map { _ in now().widgetSize(app) })
                    return .array(sections.map { .array($0.map { item in
                        if case .docks(let docks, let shown) = item { return .object([item.title: .array(docks.map { .string($0 + ($0 == shown ? " ✓" : "")) })]) }
                        if case .widget(let shown) = item {
                            return .object([item.title: .array(DockAppWidgetSize.allCases.map { .string($0.title + ($0 == shown ? " ✓" : "")) })])
                        }
                        guard case .moveTo(let workspaces, let marked) = item else { return .string(item.title) }
                        return .object([item.title: .array(workspaces.map {
                            .string(DockMenuItem.workspaceTitle($0) + (marked.contains($0) ? " ✓" : ""))
                        })])
                    }) })
                case "workspace":
                    // pilot dock workspace <app> --to <n>: Move to workspace's pick, through the same send.
                    guard let lists = desktop() else { throw ControlError(.notReady, "Pilot's workspaces are not loaded yet; ask again in a moment") }
                    guard let bundle = app.bundleID else { throw ControlError(.badValue, "\(app.name) has no bundle id, so no windows the tiler lists") }
                    let to = try lists.workspace(args.value("to")), drops = lists.drops
                    let sent: [WorkspaceAppDrop]
                    do { sent = try await drops.send(bundle, to: to) } catch { throw ControlError(.badValue, String(describing: error)) }
                    return .object(Self.dropAnswer(sent, lists: lists, windows: await drops.listed()))
                case "widget":
                    // pilot dock widget <app> [none|box|rectangle]: the app's right-click Widget pick, or what it has.
                    guard let kind = Self.widgetKind(app, now()) else {
                        throw ControlError(.badValue, "\(app.name) has no widget: Calendar, Music, Spotify, Spotifast, Weather, or the app playing now have one")
                    }
                    if let word = args.positional.dropFirst(2).first {
                        guard let size = DockAppWidgetSize(name: word) else {
                            throw ControlError(.badValue, "a widget is " + DockAppWidgetSize.allCases.map(\.rawValue).joined(separator: ", ") + ", not \(word)")
                        }
                        dock.settings.setWidget(size, kind: kind, for: app)
                    }
                    return .object(["app": .string(app.name), "kind": .string(kind.rawValue), "widget": .string(now().widgetSize(app).rawValue),
                                    "says": Self.widgetWords(app, now())])
                case "keep": if let url = app.url { edit { $0.keep(DockPin(bundleID: app.bundleID, url: url, name: app.name), dock: dockPins) } }
                case "unpin": edit { $0.unpin(app.key, dock: dockPins) }
                default: throw ControlError(.badRequest, "pilot dock menu|workspace|widget|keep|unpin <app>")
                }
                return .object(["dock": .string(now().shownName), "kept": .array(dock.settings.kept.map { .string($0.key) }), "removed": .array(dock.settings.removed.map(JSONValue.string)),
                                "pins": .array(now().pinned(dockPins).map { .string($0.name) }), "takenOut": takenOut()])
            }
            return .object([
                "on": .bool(dock.isOn), "fullscreen": .bool(dock.fullscreen), "covered": .bool(dock.covered), "size": .string(dock.settings.size.rawValue), "style": .string(dock.settings.style.rawValue),
                "magnify": .string(dock.settings.magnify.rawValue), "placement": .string(dock.settings.placement.rawValue),
                "tint": .string(dock.settings.tint.rawValue), "visualizer": .bool(dock.settings.visualizer), "stats": .array(dock.settings.options.stats.map { .string($0.rawValue) }),
                "savedAutohide": dock.state.savedAutohide.map(JSONValue.bool) ?? .null,
                "savedDelay": dock.state.delaySaved == true ? dock.state.savedDelay.map(JSONValue.number) ?? .string("absent") : .null,
                "room": .array(dock.room.map { .object(["screen": .string($0.monitor), "height": .number(Double($0.height))]) }),
                "screens": .array(dock.screens.map { name, place, hidden in
                    .object(["screen": .string(name), "workspace": place.workspace.map(JSONValue.string) ?? .null, "dock": .string(place.settings.shownName), "hidden": .bool(hidden)])
                }),
                "widgets": .array(now().widgets.map { .string($0.name) }),
                "leftOfApps": .array(now().widgets(on: .left).map { .string($0.name) }),
                "order": .array(now().shownOrder.map(JSONValue.string)), "takenOut": takenOut(), "set": .string(dock.settings.shownName), "reads": .string(now().shownName),
                "problem": dock.problem.map(JSONValue.string) ?? .null,
                "apps": .array(apps.map { app in
                    .object(["name": .string(app.name), "bundleID": app.bundleID.map(JSONValue.string) ?? .null, "pinned": .bool(app.pinned),
                             "running": .bool(app.running), "windows": .number(Double(app.windows)), "dots": .number(Double(app.dots)),
                             "click": .string(app.click.rawValue), "divider": .bool(app.divider), "widget": .string(now().widgetSize(app).rawValue),
                             "says": Self.widgetWords(app, now())])
                }),
            ])
        })
        register(ControlCollection(
            "dock-widgets", help: "The dock's widgets in order (design round 3): " + DockWidget.allCases.map(\.rawValue).joined(separator: ", ") + ", or extension:<id>, an installed extension's top bar item (pilot dock widgets lists them under fromExtensions). Each draws a glyph, a small label over a value; one whose source is not set up shows Set up. add takes --at, its place from 0 (the end without it); remove then add moves one. Both act on the dock shown, or with --dock <name> on that one, which keeps its own widgets from then on.",
            fields: [.init("item", help: "a widget: " + DockWidget.allCases.map(\.rawValue).joined(separator: ", ") + ", or extension:<id>"),
                     .init("at", help: "its place in the order, from 0; the end without it", required: false),
                     .init("dock", help: "the dock to change, by its name; the one shown without it", required: false)],
            rowKey: "item",
            list: { rows(dock()?.settings.widgets ?? []) },
            add: { args throws(ControlError) in
                let dock = try up(), item = try widget(args.value("item") ?? "")
                let at = try args.value("at").map { word throws(ControlError) -> Int in
                    guard let n = Int(word), n >= 0 else { throw ControlError(.badValue, "--at takes a place from 0") }
                    return n
                }
                let id = try picked(args, dock)
                do throws(DockWidgetError) { try dock.settings.on(id) { set throws(DockWidgetError) in try set.add(item, at: at) } } catch { throw ControlError(.badValue, error.description) }
                return rows(dock.settings.showing(id).widgets)
            },
            remove: { args throws(ControlError) in
                let dock = try up(), item = try widget(try args.word(0, "item"))
                let id = try picked(args, dock)
                do throws(DockWidgetError) { try dock.settings.on(id) { set throws(DockWidgetError) in try set.remove(item) } } catch { throw ControlError(.badValue, error.description) }
                return rows(dock.settings.showing(id).widgets)
            }))
    }

    /// The widget `app` can have in its icon's place: its saved one's, else by its bundle id or as the app playing now.
    @MainActor
    static func widgetKind(_ app: DockApp, _ settings: DockSettings) -> DockAppWidgetKind? {
        guard !app.divider else { return nil }
        return app.bundleID.flatMap { settings.appWidgets[$0]?.kind } ?? DockAppWidgetKind.of(app.bundleID, playing: NowPlaying.shared.track?.bundle)
    }

    /// What `app`'s own widget says now, as DockAppWidgetView draws it; null with none. Read, never asked:
    /// Calendar's events only while Pilot may read them, NowPlaying's track only while something watches it.
    @MainActor
    static func widgetWords(_ app: DockApp, _ settings: DockSettings, calendar: DockCalendar = .shared) -> JSONValue {
        guard let widget = app.bundleID.flatMap({ settings.appWidgets[$0] }), !app.divider else { return .null }
        // Calendar read for this answer alone: a follow it starts stops after it, one the dock holds goes on.
        let held = calendar.isFollowing
        if widget.kind == .calendar { calendar.follow(now: Date()) }
        defer { if widget.kind == .calendar, !held { calendar.stop() } }
        let face = DockAppWidgetView.face(app, widget, now: Date(), calendar: calendar)
        return .object(["label": .string(face.label), "value": .string(face.value), "warn": .bool(face.warn)])
    }

    /// An installed app by bundle id or name, for `dock keep`.
    @MainActor
    private static func installed(_ name: String) -> DockApp? {
        let found = AppsModule.installedApps().first { $0.bundle == name || $0.name.caseInsensitiveCompare(name) == .orderedSame }
        guard let bundle = found?.bundle, let url = AppsModule.url(forBundle: bundle) else { return nil }
        return DockApp(bundleID: bundle, url: url, name: found?.name ?? name, pinned: false, pid: nil, windows: 0, front: false)
    }

    /// Each widget as it shows now. While the dock draws, its readers are held and this only reads; otherwise (the dock
    /// off, the sandbox) they are held for this answer alone: the extensions asked once, the sampler's CPU reading
    /// and network readings waited for up to 7 s. Calendar is read, never asked.
    @MainActor
    static func widgetFaces(_ widgets: [DockSlot], options: DockWidgetOptions = DockWidgetOptions(), showing: Bool = false,
                            sources: BarSources? = Engine.shared?.barSources, extensionBar: ExtensionBar = .shared, calendar: DockCalendar = .shared,
                            extras: DockExtras = .shared) async -> JSONValue {
        guard let sources else { return .array([]) }
        let stats = options.stats
        let kinds = DockWidgetSources.kinds(widgets, stats: stats).subtracting([.extensions]), asked = DockWidgetSources.extensions(widgets)
        // The round 5 sources, followed for this answer alone while the dock does not show: their reads waited for.
        if !showing {
            extras.follow(widgets, options: options)
            let shown = Set(widgets.compactMap(\.widget))
            for _ in 0..<30 where shown.contains(.stacks) && options.stacks.contains(where: { extras.files[$0] == nil })
                || shown.contains(.clock) && options.sun && extras.place == nil {
                try? await Task.sleep(for: .milliseconds(100))
            }
            if shown.contains(.system), !options.topApps.isEmpty {
                for _ in 0..<40 where sources.sampler.busiestCPU.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
            }
        }
        defer { if !showing { extras.follow([], options: options) } }
        let live = extensionBar.isRunning && extensionBar.held.isSuperset(of: asked)
        if !live {
            kinds.forEach(sources.readings.hold)
            extensionBar.hold(asked, for: "pilot dock widgets")
            // A loop running (the top bar's) is nudged by the hold and answers on its own round: a second round run
            // beside it would write its older list over the answers. With none, one round here.
            if extensionBar.isRunning {
                for _ in 0..<20 where extensionBar.items.contains(where: { asked.contains($0.id) && $0.answer == nil && $0.problem == nil }) {
                    try? await Task.sleep(for: .milliseconds(200))
                }
            } else if !asked.isEmpty {
                await extensionBar.round()
            }
            if !kinds.isDisjoint(with: [.cpu, .memory, .network, .graphics, .storage, .heat, .battery, .bluetoothBatteries]) {
                // CPU's share and the network's rates need a second sample, the sampler's 5 s after the first.
                for _ in 0..<35 where sources.sampler.latestValues?.cpu == nil {
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
        }
        defer {
            if !live {
                kinds.forEach(sources.readings.release)
                extensionBar.hold([], for: "pilot dock widgets")
            }
        }
        // Calendar read for this answer alone, as above: a follow started here stops after it.
        let readsCalendar = widgets.contains(.widget(.nextEvent)) || widgets.contains(.widget(.timeline)), calendarHeld = calendar.isFollowing
        if readsCalendar { calendar.follow(now: sources.readings.now) }
        defer { if readsCalendar, !calendarHeld { calendar.stop() } }
        let reader = DockWidgetSources(sources: sources, extensionBar: extensionBar, calendar: calendar, options: options, extras: extras)
        return .array(widgets.map { widget in
            var row: [String: JSONValue] = ["widget": .string(widget.name), "reads": .string(widget.reads)]
            switch reader.body(widget) {
            case .faces(let faces):
                row["shows"] = .string("faces")
                row["faces"] = .array(faces.map { face in
                    var one: [String: JSONValue] = ["face": .string(face.words)]
                    if let tone = face.tone { one["tone"] = .string(tone.rawValue) }
                    if case .image(let data) = face.glyph { one["artwork"] = .string("\(data.count) bytes") }
                    if case .toggle(let on) = face.kind { one["on"] = on.map(JSONValue.bool) ?? .null }
                    if let look = face.look { one["look"] = .string(look) }
                    return .object(one)
                })
            case .timeline(let timeline):
                row["shows"] = .string("timeline")
                row["faces"] = .array([.object(["face": .string(timeline.label.uppercased()),
                                                "events": .array(timeline.spans.map { .string($0.title) })])])
            case .setUp(let why):
                row["shows"] = .string("set up")
                row["why"] = .string(DockWidgetBodyView.setUpWords(why))
            }
            return .object(row)
        })
    }
}
