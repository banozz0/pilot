import PilotCore
import SwiftUI

/// Which widget's settings the Dock page has open: set by a widget's right-click Widget settings…, so the page opens on
/// that widget's row with its settings showing (round 4, Sven 2026-11-13: "customise widgets aswell").
@Observable @MainActor
final class DockPageFocus {
    static let shared = DockPageFocus()
    var editing: DockSlot?

    /// The Dock page, with `slot`'s settings open (none: the page's top).
    func open(_ slot: DockSlot?) {
        editing = slot
        AppWindowController.shared.open(.dock)
    }

    /// The extension whose preferences a widget's settings show: the one it reads, or for Focus timer Pomodoro, which
    /// starts the timer.
    static func settingsID(_ slot: DockSlot) -> String? { slot.widget?.extensionID ?? slot.extensionID }

    /// The widgets whose choices are the dock's own (DockWidgetOptions).
    static let ownSettings: Set<DockWidget> = [.system, .battery, .toggles, .stacks, .clock]

    /// Whether `slot` has settings: choices of its own, or an installed extension's preferences, which `preferences`
    /// says from its id (the page from what it read, a right click from the one manifest).
    static func hasSettings(_ slot: DockSlot, preferences: (String) -> Bool = DockPageFocus.manifestHasPreferences) -> Bool {
        if let widget = slot.widget, ownSettings.contains(widget) { return true }
        return settingsID(slot).map(preferences) ?? false
    }

    nonisolated static func manifestHasPreferences(_ id: String) -> Bool {
        (try? Extension(folder: Extension.folder.appending(path: id)))?.preferences.isEmpty == false
    }
}

/// Settings › Desktop › Dock (round 4, Sven 2026-11-13: "maybe dock should have its own page in desktop"), one page
/// (pages-fill, Sven 2026-11-25, F): the dock's switch, then a column of
/// its look and behaviour, its style (the top bar's Solid, Glass and Clear), size, magnification, placement, icon colours
/// and the visualizer, beside the docks and one dock's apps and widgets: its apps to add, move and take out, then the widgets on in
/// the dock's order with Move up and Move down, the rest, and From extensions (each installed extension with a top bar
/// item no widget reads). A widget
/// with settings opens them under its row: System stats' readings, an extension's own preferences (Markets' symbols and
/// how they show, shared with its top bar item). In a narrow page the column stands over the widgets.
struct DockPage: View {
    @Environment(\.ink) private var ink
    @Environment(Engine.self) private var engine
    var focus: DockPageFocus = .shared
    var extensionBar: ExtensionBar = .shared
    /// Room for the look's column beside the widgets (`column` and the widgets' least width).
    @State private var wide = true
    /// The look's column, and the least the widgets take beside it.
    static let column: CGFloat = 460, widgets: CGFloat = 560
    /// The extensions folder it reads: the app's, or a render's.
    let folder: URL
    /// The extensions and their preferences, read as the page opens and saved as they change (the Extensions page's own
    /// model, which asks an extension's bar answer again after a save).
    @State private var prefs: ExtensionsSettings
    /// The dock Apps and Widgets edit once one is picked (DockActions.allID for All); the one on screen until then.
    @State private var picked: String?

    /// A render passes `prefs` loaded, as nothing loads before it draws.
    init(folder: URL = Extension.folder, focus: DockPageFocus = .shared, extensionBar: ExtensionBar = .shared, prefs: ExtensionsSettings? = nil) {
        self.folder = folder; self.focus = focus; self.extensionBar = extensionBar
        _prefs = State(initialValue: prefs ?? ExtensionsSettings(folder: folder))
    }

    /// The installed extensions with a top bar item no widget reads (DockWidgetSources.barExtensions), from what was read.
    private var offered: [Extension] { prefs.rows.map(\.ext).filter { $0.bar != nil && !DockWidget.extensionIDs.contains($0.id) } }

    var body: some View {
        let dock = engine.dock
        // A link or the search to the look's rows lands on its block (`dockLook`) and rings the row.
        KitLanding { front(dock) }
            .task { if !prefs.loaded { await prefs.load() } }
    }

    private func front(_ dock: DockController) -> some View {
        PageBody {
            SwitchCard(symbol: "dock.rectangle", name: "Dock", isOn: dock.isOn, busy: dock.busy,
                       detail: "Pilot's own dock at the foot of the main screen: your Dock's apps, the running ones and your widgets. On turns on the macOS Dock's auto-hide; off, or quitting Pilot, puts your setting back.") {
                dock.set(!dock.isOn)
            }
            .landingRing("dock.on")
            if let problem = dock.problem { FinePrint(text: problem, color: ink.red) }
            // The look's column beside the widgets once the page has room for both (pages-fill F), else one over the other;
            // one layout either way, so the rows keep their state as the page crosses the width.
            let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 16)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
            layout {
                lookPanel(dock).frame(width: wide ? Self.column : nil)
                widgetsAndTaken(dock)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: Bool.self) { $0.size.width >= Self.column + 16 + Self.widgets } action: { wide = $0 }
        }
    }

    /// The dock's look and behaviour: Style and Size, then magnification, placement, icon colours and the visualizer.
    private func lookPanel(_ dock: DockController) -> some View {
        TitledPanel(title: AppSection.dockLook.title) { VStack(alignment: .leading, spacing: 0) { look(dock); effects(dock) } }.id(AppSection.dockLook)
    }

    /// The docks, then the picked one's apps and widgets, and the Dock's apps taken out of All while there are any.
    private func widgetsAndTaken(_ dock: DockController) -> some View {
        let set = picked == nil ? dock.settings.shown : dock.settings.sets.first { $0.id == picked }, id = set?.id
        let pick = DockPick(settings: dock.settings, id: id) { picked = $0 ?? DockActions.allID }
        return VStack(alignment: .leading, spacing: 16) {
            TitledPanel(title: "Docks") { DockSetList(dock: dock, workspaces: engine.workspaceList.names, named: engine.presets.contents, tiling: engine.settings.tiling) }
            TitledPanel(title: "Apps") { VStack(alignment: .leading, spacing: 0) { pick; DockAppList(dock: dock, id: id) } }
            if id == nil { taken(dock) }
            TitledPanel(title: "Widgets") {
                VStack(alignment: .leading, spacing: 0) {
                    pick
                    if let set { shared(set, dock) }
                    DockWidgetList(dock: dock, id: id, offered: offered, prefs: prefs, focus: focus, extensionBar: extensionBar)
                }
            }
        }
    }

    /// Whose widgets a named dock shows: All's until one is changed on it, and back to All's.
    private func shared(_ set: DockSet, _ dock: DockController) -> some View {
        HStack {
            FinePrint(text: set.widgets == nil ? "\(set.name) shows All's widgets. Change one here and it keeps its own." : "\(set.name) keeps its own widgets. Their settings are the same in every dock.")
            Spacer()
            if set.widgets != nil { Button("Use All's widgets") { dock.settings.on(set.id) { $0.shareWidgets() } }.buttonStyle(.pilot) }
        }
        .padding(.bottom, 6)
    }

    /// The Dock's apps taken out with Remove from Dock: one not running shows nowhere else (Sven on build 2687).
    @ViewBuilder private func taken(_ dock: DockController) -> some View {
        let taken = dock.settings.showing(nil).taken(dock.currentPins)
        if !taken.isEmpty {
            TitledPanel(title: "Taken out") {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(taken.enumerated()), id: \.element.key) { i, pin in
                        BlockRow(first: i == 0) {
                            Text(pin.name).foregroundStyle(ink.text)
                            Spacer()
                            Button("Keep in Dock") { keep(pin, dock) }.buttonStyle(.pilot)
                        }
                    }
                }
                .font(ink.ui(13))
            }
        }
    }

    private func keep(_ pin: DockPin, _ dock: DockController) {
        let pins = dock.currentPins
        dock.settings.on(nil) { $0.keep(pin, dock: pins) }
    }

    @ViewBuilder private func look(_ dock: DockController) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            BlockRow(first: true) {
                Text("Style").foregroundStyle(ink.text)
                InfoMark(text: "What the dock stands on, as the top bar's Background: Solid, the theme's colour; Glass, Liquid Glass in it (Solid at 0 % Transparency); Clear, nothing, the icons and widgets straight on the wallpaper.")
                Spacer()
                Segments(selection: Binding(get: { dock.settings.style }, set: { dock.settings.style = $0 }),
                         options: TopBarBackground.allCases.map { ($0, $0.title) }, label: "Dock style")
            }
            .landingRing("dock.style")
            BlockRow {
                Text("Size").foregroundStyle(ink.text)
                Spacer()
                Segments(selection: Binding(get: { dock.settings.size }, set: { dock.settings.size = $0 }),
                         options: DockSize.allCases.map { ($0, $0.rawValue.capitalized) }, label: "Dock size")
            }
            .landingRing("dock.size")
        }
        .font(ink.ui(13))
    }

    /// The look's rows after Style and Size: how the icons grow, where the dock sits, the icons' colours and the visualizer.
    @ViewBuilder private func effects(_ dock: DockController) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            BlockRow {
                Text("Magnification").foregroundStyle(ink.text)
                InfoMark(text: "How much the icon under the pointer grows, as the macOS Dock's.")
                Spacer()
                Segments(selection: Binding(get: { dock.settings.magnify }, set: { dock.settings.magnify = $0 }),
                         options: DockMagnification.allCases.map { ($0, $0.title) }, label: "Dock magnification")
            }
            .landingRing("dock.magnify")
            // Rice round (Sven 2026-11-13, Q220 A, Q221, Q222).
            BlockRow {
                Text("Placement").foregroundStyle(ink.text)
                InfoMark(text: "Attached sits the dock on the screen's bottom edge, its bottom corners square on it, and windows end where it starts. Floating leaves a gap under it, every corner round.")
                Spacer()
                Segments(selection: Binding(get: { dock.settings.placement }, set: { dock.settings.placement = $0 }),
                         options: DockPlacement.allCases.map { ($0, $0.title) }, label: "Dock placement")
            }
            .landingRing("dock.placement")
            BlockRow {
                Text("Icon colours").foregroundStyle(ink.text)
                InfoMark(text: "Theme draws every icon in your theme's colours, its tile from the accent and its mark toward the text colour, and draws them again when you change theme. Off keeps each app's own colours.")
                Spacer()
                Segments(selection: Binding(get: { dock.settings.tint }, set: { dock.settings.tint = $0 }),
                         options: DockIconTint.allCases.map { ($0, $0.title) }, label: "Dock icon colours")
            }
            .landingRing("dock.tint")
            BlockRow {
                Text("Visualizer").foregroundStyle(ink.text)
                InfoMark(text: "Bars in the theme's colour along the screen's foot, out from the dock to both edges, moving with what your Mac plays; a flat line when nothing plays. Turning it on asks macOS for System Audio Recording: Pilot turns the sound into bars on this Mac and keeps none of it. It listens only while music plays.")
                Spacer()
                Toggle("Visualizer", isOn: Binding(get: { dock.settings.visualizer }, set: { on in Task { await dock.setVisualizer(on) } }))
                    .toggleStyle(.pilotSwitch).labelsHidden()
            }
            .landingRing("dock.visualizer")
            if dock.settings.visualizer, let problem = dock.visualizer.problem { FinePrint(text: problem, color: ink.red) }
        }
        .font(ink.ui(13))
    }
}

/// The docks (DockSet): All, then each set, the shown one marked, with Show, Rename, Delete and its workspaces; then a
/// name and New from this dock or New empty. Every edit is the dock's settings blob, which the settings process sends to the main app.
struct DockSetList: View {
    @Environment(\.ink) private var ink
    let dock: DockController
    /// The workspaces Pilot keeps, a chip each on every set; `tiling` off, there are none to be on.
    let workspaces: [String]
    /// What each is called (the Workspaces page's names).
    let named: WorkspacePresetStore.Contents
    let tiling: Bool
    @State private var draft = ""
    /// The set being renamed, and its name as typed.
    @State private var renaming: String?
    @State private var rename = ""
    @State private var problem: String?

    var body: some View {
        let settings = dock.settings
        VStack(alignment: .leading, spacing: 0) {
            FinePrint(text: "Each dock keeps its own apps, dividers and widgets, picked below; All is your Dock's apps, as before. Apps running that a dock does not keep still show after its own, and switching never quits or hides one. Switch here, from Docks on a right-click in the dock, or with a key: Binds lists Next dock and Show dock for each.")
            FinePrint(text: "Give a dock its workspaces and it shows whenever you are on one; another picked there stays until you leave. One dock at a time is on all workspaces: every one no other dock has. It stands on the main monitor, or on every monitor for the workspaces you pick."
                      + (tiling ? "" : " Workspaces need Tiling on (Windows › Tiling).")).padding(.top, 6)
            ForEach(Array(([nil] + settings.sets.map(Optional.some)).enumerated()), id: \.element?.id) { i, set in
                let name = set?.name ?? DockSet.all, shown = settings.shown?.id == set?.id
                BlockRow(first: i == 0) {
                    Image(systemName: shown ? "checkmark.circle.fill" : "circle").foregroundStyle(shown ? ink.accent : ink.line2)
                    if let set, renaming == set.id {
                        TextField("Name", text: $rename).textFieldStyle(.plain).foregroundStyle(ink.text).onSubmit { apply { try $0.renameSet(set.id, to: rename) } }
                        Spacer()
                        Button("Save") { apply { try $0.renameSet(set.id, to: rename) } }.buttonStyle(.pilot)
                    } else {
                        Text(name).foregroundStyle(ink.text)
                        Spacer()
                        if !shown { Button("Show") { problem = nil; dock.pick(set?.id) }.buttonStyle(.pilot) }
                        if let set {
                            Button("Rename") { (renaming, rename) = (set.id, set.name) }.buttonStyle(.pilot)
                            Button("Delete") { apply { try $0.deleteSet(set.id) } }.buttonStyle(.pilot)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    chips(set, settings)
                    if settings.active == set?.id, !workspaces.isEmpty { monitors(settings) }
                }
                .padding(.leading, 26).padding(.bottom, 10)
            }
            HStack(spacing: 8) {
                TextField("New dock's name", text: $draft).textFieldStyle(.roundedBorder).frame(maxWidth: 220)
                Button("New from this dock") { make(from: dock.shownPins) }.buttonStyle(.pilot)
                Button("New empty") { make(from: nil) }.buttonStyle(.pilot)
            }
            .padding(.top, 10)
            if let problem { FinePrint(text: problem, color: ink.red) }
        }
        .font(ink.ui(13))
    }

    /// A dock's workspaces: all of them, which one dock has at a time (off goes back to All), then for a set a chip each,
    /// picked or not; one another dock has says so and moves here.
    private func chips(_ set: DockSet?, _ settings: DockSettings) -> some View {
        let everywhere = settings.active == set?.id, name = set?.name ?? DockSet.all
        return HStack(spacing: 8) {
            Text("On workspaces").font(ink.ui(12)).foregroundStyle(ink.muted)
            Flow(spacing: 5, lineSpacing: 5) {
                InstrumentChip(title: "All workspaces", on: everywhere) { apply { $0.active = everywhere ? nil : set?.id } }
                    .help(everywhere ? "\(name) shows on every workspace no other dock has" : "Show \(name) on every workspace no other dock has, instead of \(settings.saved.shownName)")
                if let set { ForEach(workspaces, id: \.self) { workspace in
                    let has = settings.tied(workspace), on = has == set.id, title = named.title(for: workspace)
                    InstrumentChip(title: workspace, on: on) {
                        apply { $0.byWorkspace[workspace] = on ? nil : set.id }
                    }
                    .help(on ? "\(set.name) shows on \(title)" : settings.sets.first { $0.id == has }.map { "\(title) shows \($0.name); click to show \(set.name) there" } ?? "Show \(set.name) on \(title)")
                    .accessibilityLabel(title)
                } }
            }
        }
    }

    /// Where the dock on all workspaces stands, by workspace: on every monitor when its chip is on, else the main one.
    private func monitors(_ settings: DockSettings) -> some View {
        let own = workspaces.filter(settings.followsDefault), picked = settings.onEveryMonitor, all = own.allSatisfy(picked.contains)
        return HStack(spacing: 8) {
            Text("On every monitor").font(ink.ui(12)).foregroundStyle(ink.muted)
            Flow(spacing: 5, lineSpacing: 5) {
                InstrumentChip(title: "All of these", on: !own.isEmpty && all) { apply { $0.everyMonitor = all ? [] : own } }
                ForEach(own, id: \.self) { workspace in
                    let on = picked.contains(workspace), title = named.title(for: workspace)
                    InstrumentChip(title: workspace, on: on) {
                        apply { $0.everyMonitor = (on ? picked.filter { $0 != workspace } : picked + [workspace]).sorted() }
                    }
                    .help(on ? "On every monitor while you are on \(title); click for the main one only" : "On the main monitor only while you are on \(title); click for every monitor")
                    .accessibilityLabel(title)
                }
            }
        }
    }

    private func make(from apps: [DockApp]?) {
        apply { try $0.makeSet(draft, from: apps) }
        if problem == nil { draft = "" }
    }

    /// One edit to the dock's settings, or the refusal shown under the list.
    private func apply(_ edit: (inout DockSettings) throws -> Void) {
        var settings = dock.settings
        do {
            try edit(&settings)
            dock.settings = settings
            (problem, renaming) = (nil, nil)
        } catch { problem = (error as? DockSetError)?.description ?? "\(error)" }
    }
}

/// One dock's widgets: the ones on first, in the dock's order, then the built-in ones off, then From extensions; a switch
/// each, arrows to move one that is on, and a settings button where it has some, which opens them under its row.
struct DockWidgetList: View {
    @Environment(\.ink) private var ink
    let dock: DockController
    /// The dock's id; nil is All.
    let id: String?
    let offered: [Extension]
    let prefs: ExtensionsSettings
    let focus: DockPageFocus
    var extensionBar: ExtensionBar = .shared

    var body: some View {
        let on = dock.settings.showing(id).widgets
        let builtIn = DockWidget.allCases.map(DockSlot.widget).filter { !on.contains($0) }
        let fromExtensions = offered.map { DockSlot.extensionItem($0.id) }.filter { !on.contains($0) }
        // A row a turn ahead and a frame's worth at a time in view (Staged; page-frames-5: the list whole held Dock's first
        // visit 50 to 90 ms after it drew).
        VStack(alignment: .leading, spacing: 0) { Staged {
            ForEach(Array((on + builtIn).enumerated()), id: \.element) { i, slot in row(slot, at: on.firstIndex(of: slot), count: on.count, first: i == 0) }
            Text("From extensions").font(ink.ui(13, .semibold)).foregroundStyle(ink.text).padding(.top, 14).padding(.bottom, 4)
            if fromExtensions.isEmpty {
                FinePrint(text: offered.isEmpty ? "No installed extension has a top bar item the widgets above do not read. Any that has one can go in the dock: the catalogue's Git, Tailscale or Ghostex, or your own."
                          : "Every installed extension with a top bar item is in the dock.")
            }
            ForEach(Array(fromExtensions.enumerated()), id: \.element) { i, slot in row(slot, at: nil, count: on.count, first: i == 0) }
        } }
        .font(ink.ui(13))
    }

    @ViewBuilder private func row(_ slot: DockSlot, at: Int?, count: Int, first: Bool) -> some View {
        let open = focus.editing == slot, name = title(slot)
        VStack(alignment: .leading, spacing: 0) {
            BlockRow(first: first) {
                glyph(slot).frame(width: 18).foregroundStyle(ink.text2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).foregroundStyle(ink.text)
                    Text("Reads \(slot.reads)").font(ink.ui(11)).foregroundStyle(ink.muted).lineLimit(1)
                }
                Spacer()
                if at != nil {
                    // Its side of the apps, the top bar's sides (Sven, 2026-11-13).
                    Segments(selection: Binding(get: { dock.settings.showing(id).side(slot) }, set: { side in dock.settings.on(id) { $0.move(slot, to: side) } }),
                             options: [(TopBarSide.left, "Left"), (.right, "Right")], label: "\(name) side")
                }
                if let at {
                    Button { dock.settings.on(id) { $0.move(slot, by: -1) } } label: { Image(systemName: "chevron.up") }
                        .buttonStyle(.plain).foregroundStyle(at == 0 ? ink.line2 : ink.text2).disabled(at == 0)
                        .accessibilityLabel("Move \(name) up")
                    Button { dock.settings.on(id) { $0.move(slot, by: 1) } } label: { Image(systemName: "chevron.down") }
                        .buttonStyle(.plain).foregroundStyle(at == count - 1 ? ink.line2 : ink.text2).disabled(at == count - 1)
                        .accessibilityLabel("Move \(name) down")
                }
                if DockPageFocus.hasSettings(slot, preferences: { id in prefs.rows.first { $0.id == id }?.fields.isEmpty == false }) {
                    Button { focus.editing = open ? nil : slot } label: { Image(systemName: open ? "gearshape.fill" : "gearshape") }
                        .buttonStyle(.plain).foregroundStyle(open ? ink.accent : ink.text2)
                        .help("\(name) settings").accessibilityLabel("\(name) settings")
                }
                Toggle(name, isOn: Binding(get: { at != nil }, set: { show in
                    dock.settings.on(id) { if show { try? $0.add(slot) } else { try? $0.remove(slot) } }
                }))
                .labelsHidden().toggleStyle(.pilotSwitch)
            }
            if open { DockWidgetSettings(slot: slot, dock: dock, prefs: prefs).padding(.leading, 28).padding(.bottom, 12) }
        }
    }

    private func title(_ slot: DockSlot) -> String {
        if case .extensionItem(let id) = slot, let ext = offered.first(where: { $0.id == id }) { return ext.title }
        return DockWidgetView.title(slot, bar: extensionBar)
    }

    @ViewBuilder private func glyph(_ slot: DockSlot) -> some View {
        switch slot {
        case .widget(let widget): Image(systemName: widget.symbol)
        case .extensionItem(let id):
            if let icon = offered.first(where: { $0.id == id })?.icon, !icon.isEmpty { Text(icon) } else { Image(systemName: "puzzlepiece.extension") }
        }
    }
}

/// One widget's settings, under its row: System stats' readings (any the top bar's stats items read), or the preferences
/// of the extension it reads, drawn by the Extensions page's own form, so there is one copy of each (Markets' symbols, its
/// parts, together or in turn, shared with its top bar item).
struct DockWidgetSettings: View {
    @Environment(\.ink) private var ink
    let slot: DockSlot
    let dock: DockController
    let prefs: ExtensionsSettings
    @State private var zonesDraft: String?

    var body: some View {
        switch slot.widget {
        case .system?: VStack(alignment: .leading, spacing: 0) { stats; picks("Busiest apps", DockTopApp.allCases, \.topApps, title: \.title, least: 0) }
        case .battery?: battery
        case .toggles?: toggles
        case .stacks?: picks("Stacks", DockStack.allCases, \.stacks, title: \.title)
        case .clock?: clock
        default: extensionSettings
        }
    }

    private var options: Binding<DockWidgetOptions> { Binding(get: { dock.settings.options }, set: { dock.settings.options = $0 }) }

    /// A switch per choice, kept in the choices' own order; `least` of them stay on.
    private func picks<T: Hashable & CaseIterable>(_ heading: String, _ all: T.AllCases, _ key: WritableKeyPath<DockWidgetOptions, [T]>,
                                                   title: KeyPath<T, String>, least: Int = 1) -> some View where T.AllCases: RandomAccessCollection {
        let picked = dock.settings.options[keyPath: key]
        return VStack(alignment: .leading, spacing: 0) {
            Text(heading).font(ink.ui(12, .semibold)).foregroundStyle(ink.text2).padding(.top, 8)
            ForEach(Array(all), id: \.self) { choice in
                BlockRow {
                    Toggle(isOn: Binding(get: { picked.contains(choice) }, set: { on in
                        options.wrappedValue[keyPath: key] = all.filter { $0 == choice ? on : picked.contains($0) }
                    })) { Text(choice[keyPath: title]).foregroundStyle(ink.text) }
                    .toggleStyle(.pilotSwitchRow)
                    .disabled(picked.contains(choice) && picked.count <= least)
                }
            }
        }
    }

    private var battery: some View {
        VStack(alignment: .leading, spacing: 0) {
            BlockRow(first: true) {
                Text("Look").foregroundStyle(ink.text)
                Spacer()
                Segments(selection: options.batteryLook, options: DockBatteryLook.allCases.map { ($0, $0.title) }, label: "Battery look")
            }
            BlockRow {
                Toggle(isOn: options.batteryDevices) { Text("Bluetooth devices beside it").foregroundStyle(ink.text) }.toggleStyle(.pilotSwitchRow)
            }
            FinePrint(text: "Ring, gauge and dots draw a level: the battery's and the devices'. A Mac with no battery shows the power it draws, which has none.")
        }
    }

    private var toggles: some View {
        VStack(alignment: .leading, spacing: 0) {
            picks("Buttons", DockToggle.allCases, \.toggles, title: \.title)
            BlockRow {
                Text("Do Not Disturb runs").foregroundStyle(ink.text)
                InfoMark(text: "macOS lets no app switch Focus, so the button runs a Shortcut of yours that does (Shortcuts › Set Focus). Empty: it opens Focus settings.")
                Spacer()
                TextField("Shortcut name", text: options.dndShortcut).textFieldStyle(.roundedBorder).frame(width: 170)
            }
        }
    }

    private var clock: some View {
        VStack(alignment: .leading, spacing: 0) {
            BlockRow(first: true) {
                Text("Look").foregroundStyle(ink.text)
                Spacer()
                Segments(selection: options.clockLook, options: DockClockLook.allCases.map { ($0, $0.title) }, label: "Clock look")
            }
            BlockRow {
                Text("World clocks").foregroundStyle(ink.text)
                InfoMark(text: "Up to three time zones, by their ids: Asia/Tokyo, America/New_York.")
                Spacer()
                // Typed into a draft, applied on Return, so a half-typed zone ("Asia/Tok") is never dropped mid-word.
                TextField("Asia/Tokyo, America/New_York", text: Binding(get: { zonesDraft ?? dock.settings.options.zones.joined(separator: ", ") },
                                                                        set: { zonesDraft = $0 }))
                    .textFieldStyle(.roundedBorder).frame(width: 220)
                    .onSubmit {
                        guard let draft = zonesDraft else { return }
                        try? dock.settings.options.set("zones", [draft])
                        zonesDraft = nil
                    }
            }
            BlockRow {
                Toggle(isOn: options.sun) { Text("Sunrise and sunset").foregroundStyle(ink.text) }.toggleStyle(.pilotSwitchRow)
            }
            FinePrint(text: "The sun's times are where this time zone's city stands, from macOS's own list: no Location needed.")
        }
    }

    @ViewBuilder private var extensionSettings: some View {
        if let id = DockPageFocus.settingsID(slot) {
            if let row = prefs.rows.first(where: { $0.id == id }) {
                if row.fields.isEmpty {
                    FinePrint(text: "\(row.ext.title) has no settings.")
                } else {
                    VStack(alignment: .leading, spacing: 4) {
                        ExtensionSettingsForm(row: row, settings: prefs)
                        FinePrint(text: "\(row.ext.title)'s own settings: the top bar's \(row.ext.title) item shows them too.")
                    }
                }
            } else if prefs.loaded {
                FinePrint(text: "The \(id) extension is not installed.")
            }
        }
    }

    /// A switch per reading; the last one on stays.
    private var stats: some View {
        let picked = dock.settings.options.stats
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(MenuBarStats.Stat.allCases.enumerated()), id: \.element) { i, stat in
                BlockRow(first: i == 0) {
                    Toggle(isOn: Binding(get: { picked.contains(stat) }, set: { on in
                        dock.settings.options.pick(on ? picked + [stat] : picked.filter { $0 != stat })
                    })) { Text(BarKind(stat).title).foregroundStyle(ink.text) }
                    .toggleStyle(.pilotSwitchRow)
                    .disabled(picked == [stat])
                }
            }
            FinePrint(text: "Any reading the top bar's stats items show; one this Mac lacks (a GPU's, a battery's) is left out of the dock.")
        }
    }
}
