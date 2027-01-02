import PilotCore
import SwiftUI

/// The picked widget's settings, under the page's dock: the dock's own choices (System stats' readings, the clock's look),
/// or the preferences of the extension it reads, by the Extensions page's own form, so there is one copy of each.
struct DockWidgetSettings: View {
    @Environment(\.style) private var style
    let slot: DockSlot
    let dock: DockController
    let prefs: ExtensionsSettings
    /// Its height changed: the card it stands on goes along.
    let grew: () -> Void
    @State private var zonesDraft: String?
    @State private var zonesProblem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch slot.widget {
            case .system?:
                row("Readings", "Pick from the readings that the top bar can show. If your Mac doesn't have one, the dock leaves it out.", first: true) {
                    chips(MenuBarStats.Stat.allCases, title: { BarKind($0).title }, picked: dock.settings.options.stats, least: 1) { stat, on in
                        let picked = dock.settings.options.stats
                        dock.settings.options.pick(on ? picked + [stat] : picked.filter { $0 != stat })
                    }
                }
                row("Busiest apps") { picks(DockTopApp.self, \.topApps, title: \.title, least: 0) }
            case .battery?:
                row("Look", "Ring, gauge and dots show how full the battery of your Mac and your devices is. A Mac without a battery shows the power it uses instead, which has no level.", first: true) {
                    Segments(selection: options.batteryLook, options: DockBatteryLook.allCases.map { ($0, $0.title) }, label: "Battery look").fixedSize()
                }
                row("Devices") { Toggle("Show your Bluetooth devices beside it", isOn: options.batteryDevices).fixedSize() }
            case .toggles?:
                row("Buttons", first: true) { picks(DockToggle.self, \.toggles, title: \.title) }
                row("Do Not Disturb", "macOS doesn't let apps switch Focus, so this button runs a Shortcut of yours that does it (Shortcuts › Set Focus). Leave it empty to open the Focus settings instead.") {
                    TextField("Shortcut name", text: options.dndShortcut).pilotField().frame(width: 240)
                }
            case .stacks?:
                row("Stacks", first: true) { picks(DockStack.self, \.stacks, title: \.title) }
            case .clock?: clock
            default: extensionSettings
            }
            if !dock.settings.sets.isEmpty, slot.widget.map(DockPageFocus.ownSettings.contains) == true { line("These settings are the same in every dock.") }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in grew() }
    }

    private var options: Binding<DockWidgetOptions> { Binding(get: { dock.settings.options }, set: { dock.settings.options = $0 }) }

    private func row(_ name: String, _ info: String? = nil, first: Bool = false, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .center, spacing: 0) {
            HStack(spacing: 6) {
                Text(name).styleText(\.body).foregroundStyle(style.color(\.text))
                if let info { InfoMark(text: info) }
            }
            .frame(width: 140, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
        .padding(.vertical, 11).frame(minHeight: 50)
        .overlay(alignment: .top) { RowRule(first: first) }
    }

    /// A chip per choice, kept in the choices' own order; `least` of them stay on.
    private func picks<T: Hashable & CaseIterable & Sendable>(_ kind: T.Type, _ key: WritableKeyPath<DockWidgetOptions, [T]>, title: KeyPath<T, String>, least: Int = 1) -> some View {
        let picked = dock.settings.options[keyPath: key], all = Array(T.allCases)
        return chips(all, title: { $0[keyPath: title] }, picked: picked, least: least) { choice, on in
            options.wrappedValue[keyPath: key] = all.filter { $0 == choice ? on : picked.contains($0) }
        }
    }

    private func chips<T: Hashable & Sendable>(_ all: [T], title: @escaping (T) -> String, picked: [T], least: Int, set: @escaping (T, Bool) -> Void) -> some View {
        Flow(spacing: 6, lineSpacing: 6) {
            ForEach(all, id: \.self) { choice in
                let on = picked.contains(choice), last = on && picked.count <= least
                InstrumentChip(title: title(choice), on: on) { if !last { set(choice, !on) } }
                    .help(last ? "One always stays on" : "")
            }
        }
    }

    @ViewBuilder private var clock: some View {
        row("Look", first: true) { Segments(selection: options.clockLook, options: DockClockLook.allCases.map { ($0, $0.title) }, label: "Clock look").fixedSize() }
        row("World clocks", "Add up to three time zones by their ids, like Asia/Tokyo or America/New_York. Press Return to set them.") {
            // Typed into a draft, applied on Return, so a half-typed zone ("Asia/Tok") is never dropped mid-word.
            TextField("Asia/Tokyo, America/New_York", text: Binding(get: { zonesDraft ?? dock.settings.options.zones.joined(separator: ", ") }, set: { zonesDraft = $0 }))
                .pilotField().frame(width: 300)
                .onSubmit {
                    guard let draft = zonesDraft else { return }
                    do {
                        try dock.settings.options.set("zones", [draft])
                        (zonesDraft, zonesProblem) = (nil, nil)
                    } catch DockOptionError.badValue(_, let zone, _) {
                        zonesProblem = "macOS has no time zone named “\(zone)”. Write it like Asia/Tokyo."
                    } catch { zonesProblem = String(describing: error) }
                }
        }
        if let zonesProblem { Text(zonesProblem).styleText(\.caption).foregroundStyle(style.color(\.problem)).padding(.leading, 140).padding(.bottom, 10) }
        row("Sun", "The times are for the city of your time zone. macOS has a list of those cities, so Pilot doesn't need your location.") {
            Toggle("Show sunrise and sunset", isOn: options.sun).fixedSize()
        }
    }

    @ViewBuilder private var extensionSettings: some View {
        if let id = DockPageFocus.settingsID(slot) {
            if let row = prefs.rows.first(where: { $0.id == id }) {
                if row.fields.isEmpty {
                    line("\(row.ext.title) has no settings.")
                } else {
                    ExtensionSettingsForm(row: row, settings: prefs, columns: 2).padding(.top, 10)
                    line("The \(row.ext.title) item in the top bar uses these settings too.")
                }
            } else if prefs.loaded {
                line("The \(id) extension is not installed.")
            }
        }
    }

    private func line(_ text: String) -> some View {
        Text(text).styleText(\.caption).foregroundStyle(style.color(\.text3)).padding(.vertical, 10)
    }
}

/// A dock's name, in a popup: a new one's, or another for one there is. What is wrong with it is said under the field.
struct DockNameBox: View {
    struct Choice: Identifiable {
        let title: String
        /// What is wrong with the name; nil once it is done.
        let act: (String) -> String?
        var id: String { title }
    }

    @Environment(\.style) private var style
    let title: String
    let prompt: String
    @State var name: String
    let choices: [Choice]
    let done: () -> Void
    @State private var problem: String?
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).styleText(\.title).foregroundStyle(style.color(\.text))
            TextField(prompt, text: $name).pilotField().focused($typing).onSubmit { choices.first.map(run) }
            if let problem { Text(problem).styleText(\.caption).foregroundStyle(style.color(\.problem)).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 8) { ForEach(choices) { choice in Button(choice.title) { run(choice) } } }
        }
        .frame(width: 270, alignment: .leading).padding(16)
        .onAppear { typing = true }
    }

    private func run(_ choice: Choice) {
        problem = choice.act(name)
        if problem == nil { done() }
    }
}

/// Asks before a named dock goes, in a popup like its name's.
struct DockDeleteBox: View {
    @Environment(\.style) private var style
    let name: String
    /// Whether to delete it.
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Delete “\(name)”?").styleText(\.title).foregroundStyle(style.color(\.text))
            Text("Its apps stay on your Mac. You can't undo this.").styleText(\.body).foregroundStyle(style.color(\.text2))
            HStack(spacing: 8) {
                Button("Delete dock", role: .destructive) { answer(true) }
                Button("Cancel") { answer(false) }.keyboardShortcut(.cancelAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true).frame(width: 270, alignment: .leading).padding(16)
    }
}
