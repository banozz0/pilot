import PilotCore
import SwiftUI

/// Binds › Overlay (story 56, Sven 2026-10-10: "a list of all keybinds and let me toggle"): what holding Hyper shows. The
/// mode on top, then, in My own pick alone (Sven, 2026-11-27: the groups crowded Binds), every bind of the active preset
/// the overlay can show, grouped by module with its key and a switch, searched; Show all goes back to Every bind, the
/// default. `pilot set` still switches one in any mode, turning the overlay to My own pick from what it shows now. Its blocks stand on Keys' More (simplify-pages T14), the first
/// a place and the page's old intro its note.
struct OverlayPicksBlocks: View {
    @Environment(Engine.self) private var engine
    @Environment(\.ink) private var ink
    /// The window's search, until the page's own box is typed in.
    let search: String
    @State private var query: String

    init(search: String = "", query: String = "") {
        self.search = search
        _query = State(initialValue: query)
    }

    var body: some View {
        @Bindable var settings = engine.settings
        // From the mode and the pick, both stored settings, so a switch redraws the page.
        let shown = engine.overlayShown()
        let all = OverlayPage.choices(store: engine.binds.store, actions: engine.bindActions, shown: shown)
        let total = all.reduce(0) { $0 + $1.choices.count }, on = shown.count
        let head = KitBlock(title: "The overlay shows", symbol: "rectangle.grid.2x2",
                            note: "\(Self.intro(delay: settings.overlayDelay)) \(Self.introInfo)") {
            OverlayHoldRow()
            BlockRow {
                Segments(selection: $settings.overlayMode, options: OverlayPage.Mode.allCases.map { ($0, $0.title) }, label: "The overlay shows")
                InfoMark(text: "The overlay can show every bind, the 12 you press most on each page, or only the binds you switch on below.")
                Spacer(minLength: 8)
                Text("\(on) of \(total) binds").font(ink.ui(12)).foregroundStyle(ink.muted)
            }
            BlockRow {
                Text(Self.modeLine(settings.overlayMode)).font(ink.ui(12)).foregroundStyle(ink.muted).fixedSize(horizontal: false, vertical: true)
                InfoMark(text: "Show all goes back to Every bind, which is the default. Show none switches every bind off, so you can switch on only the ones you want.")
                Spacer(minLength: 8)
                Button("Show all") { settings.overlayMode = .every }.buttonStyle(.pilot)
                    .help("Shows every bind, which is the default")
                Button("Show none") { settings.pickOverlay([]) }.buttonStyle(.pilot)
                    .help("Switches every bind off, so you can switch on the ones you want")
            }
        }
        head.moreBlock(.overlay)
        if settings.overlayMode == .pick { switches(settings, shown: shown, all: all, total: total) }
    }

    /// My own pick's switches: the search, then a group per module, a switch per bind.
    @ViewBuilder private func switches(_ settings: PilotSettings, shown: Set<String>, all: [OverlayPage.Group], total: Int) -> some View {
        let typed = query.isEmpty ? search : query
        let groups = typed.isEmpty ? all : OverlayPage.choices(store: engine.binds.store, actions: engine.bindActions, shown: shown, search: typed)
        SearchBox(prompt: "Search binds", text: $query).padding(.vertical, 8)
        if groups.isEmpty { EmptyState(title: total == 0 ? "No binds on Hyper yet" : "No bind matches", line: total == 0 ? nil : "Try another word.") }
        // Lazy: a switch row for every bind, under the keyboard and below the fold, cost about 160 ms of each switch to
        // Keys when built at once (bug 8, tester's feedback 2026-11-18); only the rows scrolled to are built. Each group's
        // rows are lazy too: a tall window shows the first groups under the keyboard, and a group built whole (every
        // Windows bind) still cost about 240 ms of each switch in a 1676 x 1268 window (test-22 bug 3).
        LazyVStack(alignment: .leading, spacing: 0) { ForEach(groups) { group in
            KitBlock(title: Abilities.title(group.module), symbol: AbilitiesList.symbol(group.module)) {
                LazyVStack(alignment: .leading, spacing: 0) { ForEach(group.choices) { choice in
                    BlockRow(first: choice.id == group.choices.first?.id) {
                        Toggle(isOn: Binding(get: { choice.shown }, set: { settings.showInOverlay(choice.id, $0, shown: shown) })) {
                            HStack(spacing: 10) {
                                Text(choice.label).foregroundStyle(ink.text).lineLimit(1)
                                Spacer(minLength: 8)
                                Kbd(text: choice.key)
                            }
                        }
                        .toggleStyle(.pilotSwitchRow(info: Abilities.what(choice.id, label: choice.label)))
                        .accessibilityLabel("Show \(choice.label), \(choice.key), in the overlay")
                    }
                } }
            }
        } }
    }

    static func intro(delay: TimeInterval) -> String {
        "Hold Hyper for \(delay.formatted()) s without another key to see the overlay. Below, you switch on the binds it shows."
    }
    static let introInfo = "Press Shift or Ctrl to turn its page. Your pick counts for every preset, and each bind shows the key that preset gives it."

    /// What the mode in use means here, under the switches.
    static func modeLine(_ mode: OverlayPage.Mode) -> String {
        switch mode {
        case .every: "Every bind shows. My own pick shows only the binds you switch on."
        case .mostUsed: "Each page shows its 12 most pressed binds. My own pick shows only the binds you switch on."
        case .pick: "Only the binds you switched on show."
        }
    }
}

/// Whether holding Hyper shows the overlay, and after how long (Sven, 2026-10-19), a tenth a step.
struct OverlayHoldRow: View {
    @Environment(Engine.self) private var engine
    @Environment(\.ink) private var ink

    static let title = "Show it when I hold Hyper", info = "Hold the Hyper key this long to see its binds. Press Shift or Ctrl to turn the page."
    static let delays = stride(from: HoldOverlay.delayRange.lowerBound, through: HoldOverlay.delayRange.upperBound + 0.01, by: 0.1).map { HoldOverlay.clamped(delay: $0) }
    static let words = delays.map { "\($0.formatted(.number.precision(.fractionLength(1)))) s" }

    var body: some View {
        @Bindable var settings = engine.settings
        BlockRow(first: true) {
            Text(Self.title)
            InfoMark(text: Self.info)
            Spacer()
            Text("after").font(ink.ui(12)).foregroundStyle(ink.muted)
            Picker("Hold before the overlay shows", selection: $settings.overlayDelay) {
                ForEach(Self.delays.indices, id: \.self) { Text(Self.words[$0]).tag(Self.delays[$0]) }
            }
            .labelsHidden().fixedSize()
            Toggle(Self.title, isOn: $settings.overlayEnabled).toggleStyle(.pilotSwitch)
        }
    }
}
