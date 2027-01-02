import PilotCore
import SwiftUI

/// Settings › Desktop › Menu bar: the macOS menu bar and Pilot's top bar on one page, the bar itself with every item under it
/// (Sven's pick). Drawn by MenuBarPageView; this holds what it reads, and the top bar's switch over it.
struct MenuBarPage: View {
    @Environment(Engine.self) private var engine
    let model: AppWindowModel
    /// A render's bar; nil shows the one picked last.
    var placement: BarPlacement?
    var nicknames: DisplayNicknames = .shared
    var extensionBar: ExtensionBar = .shared

    var body: some View {
        let topBar = engine.topBar
        VStack(alignment: .leading, spacing: 0) {
            MenuBarPageHost(model: model, live: model.live) { MenuBarPageState(engine: engine, placement: placement, extensionBar: extensionBar, nicknames: nicknames) }
            // The pill's block once it ships (PillFeature, Sven on build 2425).
            if PillFeature.released { PillEditor(extensionBar: extensionBar) }
        }
        .pageBar {
            Text("Top bar").styleText(\.body)
            InfoMark(text: "Shows Pilot's own bar in place of the macOS menu bar. The menu bar hides, but it still slides down when you point at the top edge of the screen. Items that are in both bars move to Pilot's bar. Turn this off to get the menu bar back as it was.")
            Toggle("Top bar", isOn: Binding(get: { topBar.isOn }, set: { _ in topBar.set(!topBar.isOn) })).labelsHidden().toggleStyle(.pilotSwitch)
                .disabled(topBar.busy || BarItemsStore.shared.loadError != nil)
        }
    }

    static func screenRows(_ screens: [TopBarGeometry.Screen]) -> [(id: String, screen: TopBarGeometry.Screen, displayUUID: String?)] {
        let uuids = screens.map { $0.displayUUID.flatMap(UUID.init(uuidString:))?.uuidString }
        return screens.enumerated().map { index, screen in
            let uuid = uuids[index].flatMap { value in uuids.filter { $0 == value }.count == 1 ? value : nil }
            return (id: uuid ?? "unidentified-\(index)", screen: screen, displayUUID: uuid)
        }
    }

    /// Whether the strip draws macOS's clock: only while Pilot's own clock item is not among `slots`, so it shows once.
    static func showsMacClock(_ slots: [BarSlot]) -> Bool { !slots.contains { $0.kinds.contains(.clock) } }

    /// The clock item's text as the bars draw it in its style, with `pattern` for the time: "Sun 18 Oct  13:27".
    static func clockPreview(_ settings: BarSettings, pattern: TopBarClockFormat, now: Date) -> String {
        var inputs = BarInputs()
        inputs.now = now
        return BarParts.text(BarParts.parts(settings.entry(.clock), inputs, clock: pattern, zone: settings.clockZone) ?? [])
    }
}

private struct MenuBarPageHost: NSViewRepresentable {
    @Environment(Engine.self) private var engine
    @Environment(\.style) private var style
    @Environment(\.pageShown) private var shown
    @Environment(\.blockLanding) private var landing
    @Environment(\.landingRing) private var ring
    @Environment(\.lookPreviewStill) private var still
    let model: AppWindowModel
    /// The window is in use: the page reads only then.
    let live: Bool
    let make: () -> MenuBarPageState

    func makeNSView(context: Context) -> MenuBarPageView { MenuBarPageView(engine: engine, model: model, state: make(), style: style, still: still) }
    func updateNSView(_ view: MenuBarPageView, context: Context) { (view.style, view.live, view.shown, view.landing, view.ringed) = (style, live, shown, landing, ring) }
}

extension BarPlacement {
    var title: String {
        switch self {
        case .menuBar: "Menu bar"
        case .topBar: "Top bar"
        case .both: "Both"
        }
    }
}

extension BarKind {
    /// The item's symbol on the page.
    var symbol: String {
        switch self {
        case .pilot: PilotMarkShape.symbol
        case .workspaces: "square.grid.2x2"
        case .focusedApp: "macwindow"
        case .otherApps: "ellipsis.circle"
        case .appMenus: "filemenu.and.selection"
        // The readings: their stat's, which the dock's System stats draws too.
        case .cpu, .memory, .network, .graphics, .storage, .heat, .battery, .bluetoothBatteries: stat?.symbol ?? "gauge"
        case .keepAwake: "cup.and.saucer"
        case .power: "power"
        case .volume: "speaker.wave.2"
        case .keyboardLayout: "keyboard"
        case .wifi: "wifi"
        case .displays: "display"
        case .terminal, .askAI, .pill: BarParts.dropSymbol(self)
        case .capture: BarParts.captureSymbol
        case .modes: BarParts.statusSymbol
        case .clock: "clock"
        case .timer: "timer"
        case .notifications: "bell"
        case .extensions: "puzzlepiece.extension"
        case .spacer: "arrow.left.and.right"
        case .divider: "line.diagonal"
        case .group: "rectangle.3.group"
        }
    }
}
