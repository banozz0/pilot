import PilotCore
import SwiftUI

/// The dock the page's Apps and Widgets edit: a chip for each, the one on screen until another is picked; nothing while
/// All is the only one.
struct DockPick: View {
    @Environment(\.ink) private var ink
    let settings: DockSettings
    let id: String?
    let pick: (String?) -> Void

    var body: some View {
        if !settings.sets.isEmpty {
            HStack(spacing: 8) {
                Text("Dock").font(ink.ui(12)).foregroundStyle(ink.muted)
                Flow(spacing: 5, lineSpacing: 5) {
                    ForEach([nil] + settings.sets.map(Optional.some), id: \.?.id) { set in
                        InstrumentChip(title: set?.name ?? DockSet.all, on: set?.id == id) { pick(set?.id) }
                    }
                }
            }
            .padding(.bottom, 8)
        }
    }
}

/// One dock's apps and dividers in order, shown or not (Sven, 2026-12-12: "how do i add apps to a certain dock"): Add an
/// app from the installed ones, drag a row or use its arrows to move it, its minus to take it out. Finder stays first.
struct DockAppList: View {
    @Environment(\.ink) private var ink
    let dock: DockController
    /// The dock's id; nil is All.
    let id: String?
    /// The installed apps, read off the main actor as the list shows.
    @State private var choices: [(name: String, bundle: String)] = []

    var body: some View {
        let pins = dock.currentPins, apps = dock.pinList(id)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(apps.enumerated()), id: \.element.key) { i, app in
                BlockRow(first: i == 0) { row(app, at: i, in: apps, pins: pins) }
                    .contentShape(.rect)
                    .accessibilityAction(named: "Move \(app.name) up") { move(app.key, to: i - 1, in: apps) }
                    .accessibilityAction(named: "Move \(app.name) down") { move(app.key, to: i + 1, in: apps) }
                    .draggable(app.key) { Text(app.name).padding(4) }
                    .dropDestination(for: String.self) { dropped, _ in
                        guard let key = dropped.first, apps.contains(where: { $0.key == key }) else { return false }
                        move(key, to: i, in: apps)
                        return true
                    }
            }
            HStack(spacing: 8) {
                AppPickerField(bundle: nil, name: "Add an app…", label: "Add an app", compact: true, symbol: "plus") {
                    let held = Set(apps.compactMap(\.bundleID))
                    ForEach(choices.filter { !held.contains($0.bundle) }, id: \.bundle) { app in
                        Button { add(app, pins: pins) } label: { AppMenuItem(name: app.name, bundle: app.bundle) }
                    }
                }
                .frame(width: 220)
                Button("Add divider") { edit { $0.addDivider(after: nil, among: apps) } }.buttonStyle(.pilot)
            }
            .padding(.top, 10)
        }
        .font(ink.ui(13))
        .task { choices = await AppsModule.pickableAppsOffMain() }
    }

    private func row(_ app: DockApp, at i: Int, in apps: [DockApp], pins: [DockPin]) -> some View {
        let reach = DockSettings.reach(of: app.key, in: apps)
        return HStack(spacing: 10) {
            GripDots().foregroundStyle(ink.muted).frame(width: 14).opacity(reach == nil ? 0 : 1).help("Drag to move")
            if app.divider {
                Rectangle().fill(ink.muted).frame(width: 1, height: 16).frame(width: 18)
            } else {
                AppIcon(name: app.name, bundle: app.bundleID, size: 18)
            }
            Text(app.name).foregroundStyle(app.divider ? ink.muted : ink.text).lineLimit(1)
            Spacer(minLength: 6)
            if let reach {
                IconButton(symbol: "chevron.up", label: "Move \(app.name) up", size: 22, glyph: 11) { move(app.key, to: i - 1, in: apps) }
                    .disabled(i == reach.lowerBound).kitDimmed(i > reach.lowerBound)
                IconButton(symbol: "chevron.down", label: "Move \(app.name) down", size: 22, glyph: 11) { move(app.key, to: i + 1, in: apps) }
                    .disabled(i == reach.upperBound).kitDimmed(i < reach.upperBound)
                IconButton(symbol: "minus", label: "Remove \(app.name)", size: 22, glyph: 11) {
                    edit { if app.divider { $0.removeDivider(app.key) } else { $0.unpin(app.key, dock: pins) } }
                }
            } else {
                Text("Always first").font(ink.ui(11)).foregroundStyle(ink.muted)
            }
        }
    }

    private func add(_ app: (name: String, bundle: String), pins: [DockPin]) {
        guard let url = AppsModule.url(forBundle: app.bundle) else { return }
        edit { $0.keep(DockPin(bundleID: app.bundle, url: url, name: app.name), dock: pins) }
    }

    private func move(_ key: String, to index: Int, in apps: [DockApp]) { edit { $0.moveApp(key, to: index, among: apps) } }

    private func edit(_ change: (inout DockSettings) -> Void) { withAnimation(Kit.change) { dock.settings.on(id, change) } }
}
