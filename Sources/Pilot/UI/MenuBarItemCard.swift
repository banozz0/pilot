import AppKit
import PilotCore
import SwiftUI

/// The picked item's settings, under it on the page's bar: its styles as the bar draws them, and what else it has. Made as
/// an item is picked.
struct MenuBarItemCard: View {
    @Environment(\.style) private var style
    let state: MenuBarPageState
    let pick: MenuBarPageState.Pick
    /// It changed its height: the stage goes along.
    let grew: () -> Void
    /// The clock's own pattern as it is typed, set on Return so the bars never draw a half-typed one; nil while a ready one is picked.
    @State private var pattern: String?
    private static let wide: CGFloat = 540

    private var store: BarItemsStore { state.store }
    private var kind: BarKind? { pick.item.drawnKind }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch kind {
            case .group?: group
            case .clock?: clock
            case .otherApps?: otherApps
            case .notifications?:
                row("Notifications") {
                    Text(state.bellInDock ? "In Pilot's dock, so the bell shows nothing here." : "Pilot's bell, with the number of new ones.").styleText(\.caption).foregroundStyle(style.color(\.text3))
                    Button("Change…") { state.asksNotifications() }.buttonStyle(InstrumentButtonStyle())
                }
            case let kind? where kind.styles.count > 1:
                row(kind.title) { styles(kind) }
                if kind == .spacer { rule; spacer }
            default:
                row(state.name(pick.item)) {
                    Text(kind == nil ? "Comes from an extension. Its settings are on the Extensions page." : "This one has nothing to set.").styleText(\.caption).foregroundStyle(style.color(\.text3))
                }
            }
        }
        .padding(.horizontal, 16)
        .frame(minWidth: [.clock, .otherApps, .group].contains(kind) ? Self.wide : 0)
        .fixedSize(horizontal: true, vertical: true)
        .background(style.color(\.panel), in: .rect(cornerRadius: 12, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(style.color(\.line2)) }
        .environment(\.barPreview, true)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { _ in grew() }
    }

    private var rule: some View { style.color(\.line).frame(height: 1) }

    private func row(_ name: String, _ info: String? = nil, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Text(name).styleText(\.strong).foregroundStyle(style.color(\.text)).fixedSize()
                if let info { InfoMark(text: info) }
            }
            Spacer(minLength: 24)
            content()
        }
        .padding(.vertical, 10).frame(minHeight: 54)
    }

    private func styles(_ kind: BarKind) -> some View {
        HStack(spacing: 8) {
            ForEach(kind.styles, id: \.self) { each in
                let entry = state.entry(kind, each), on = store.settings.entry(kind).style == each, title = each.title.prefix(1).uppercased() + each.title.dropFirst()
                MenuBarTile(on: on, label: "\(kind.title) style: \(title)") { store.settings.set(kind, style: each) } content: {
                    if kind == .otherApps || !state.draws(entry) || each == .twoZones && store.settings.clockZone == nil {
                        HStack(spacing: 7) {
                            if kind == .otherApps { Image(systemName: Self.symbols[each] ?? kind.symbol).font(.system(size: 11)) }
                            Text(title).styleText(\.body)
                        }
                    } else {
                        MenuBarFace(entry: entry, state: state).environment(\.inTopBar, kind == .workspaces)
                    }
                }
                .help(title)
            }
        }
    }
    private static let symbols: [BarStyle: String] = [.grid: "square.grid.2x2", .list: "list.bullet", .row: "rectangle.split.1x2", .oneButton: "chevron.down"]

    // MARK: A spacer

    /// Saved once, as the slider is let go; Reset gives back its style's width.
    private var spacer: some View {
        let entry = store.settings.entry(.spacer), width = Int(BarSpacer.width(entry))
        return row("Width") {
            Slider(value: Binding(get: { BarSpacer.width(store.settings.entry(.spacer)) }, set: { store.settings.setSpacer(width: $0) }), in: BarSpacer.widths) {
                if $0 { store.hold() } else { store.release() }
            }
            .controlSize(.small).frame(width: 160).accessibilityLabel("Spacer width").accessibilityValue("\(width) points")
            Text("\(width) pt").styleText(\.key).foregroundStyle(style.color(\.text2)).monospacedDigit().frame(width: 48, alignment: .trailing)
            Button("Reset") { store.settings.setSpacer(width: nil) }.buttonStyle(InstrumentButtonStyle()).disabled(entry.width == nil)
        }
    }

    // MARK: The clock

    private var clock: some View {
        let saved = store.settings.clock, own = pattern != nil || !TopBarClockFormat.presets.contains { $0.format == saved }
        let ready: [(value: String, title: String)] = TopBarClockFormat.presets.map { ($0.format.rawValue, $0.title) } + [("", "Your own")]
        return Group {
            row("Clock", "What the clock shows: the time, the date and the time, or the time here and in a second time zone.") { styles(.clock) }
            rule
            row("Time", "How the clock writes the time. The style above can add the date or a second time zone around it.") {
                Segments(selection: Binding(get: { own ? "" : saved.rawValue }, set: { raw in
                    pattern = raw.isEmpty ? saved.rawValue : nil
                    if !raw.isEmpty { store.settings.clock = TopBarClockFormat(rawValue: raw) }
                }), options: ready, label: "Time")
            }
            if own {
                let typed = pattern ?? saved.rawValue
                rule
                row("Time pattern", "Type a date pattern and press Return. HH is the hour, mm the minutes and ss the seconds, and h:mm a gives you a 12-hour clock.") {
                    Text("The bar shows \(MenuBarPage.clockPreview(store.settings, pattern: TopBarClockFormat(rawValue: typed), now: .now))")
                        .styleText(\.caption).foregroundStyle(style.color(\.text3)).monospacedDigit().lineLimit(1)
                    TextField("Time pattern", text: Binding(get: { typed }, set: { pattern = $0 }))
                        .labelsHidden().styleText(\.key).pilotField().frame(width: 130)
                        .onSubmit { if let pattern, !pattern.isEmpty { store.settings.clock = TopBarClockFormat(rawValue: pattern) } }
                }
            }
        }
    }

    // MARK: Other apps

    @ViewBuilder private var otherApps: some View {
        let apps = state.engine.barSources.readings.menuApps, pictures = apps.pictures, kept = store.settings.entry(.otherApps).keptApps
        row("Other apps") { styles(.otherApps) }
        rule
        row("Show exact menu bar items", "The Other apps panel shows each icon as it looks in the menu bar. This needs Screen Recording. When this is off, each app's item is a plain glyph."
            + (apps.opensInPlace ? " On macOS 27.2, the menu of an app opens at its own place in the menu bar, not under the panel." : "")) {
            if store.settings.exactMenuItems, pictures.lacksPermission {
                Button("Allow Screen Recording…") { PermissionDragPanel.openScreenRecording() }.buttonStyle(InstrumentButtonStyle())
            }
            Toggle("Show exact menu bar items", isOn: Binding(get: { store.settings.exactMenuItems }, set: { on in
                store.settings.exactMenuItems = on
                pictures.toggled()
            }))
            .labelsHidden().toggleStyle(.pilotSwitch)
        }
        rule
        row("Shown in the bar", "To add an app, right-click it in the Other apps panel and pick Show in the bar. You can also right-click its icon in the bar to move it back.") {
            if kept.isEmpty { Text("None yet").styleText(\.caption).foregroundStyle(style.color(\.text3)) }
            Flow(spacing: 6, lineSpacing: 6) {
                ForEach(kept, id: \.self) { bundle in
                    let name = AppsModule.displayName(bundle)
                    InstrumentChipFace(title: name, remove: { store.settings.keep(bundle, false) })
                        .help("\(OtherAppsPanel.moveBack): \(name)")
                        .accessibilityElement(children: .ignore).accessibilityLabel("\(name), \(OtherAppsPanel.moveBack)").accessibilityAddTraits(.isButton)
                        .accessibilityAction { store.settings.keep(bundle, false) }
                }
            }
            .frame(maxWidth: kept.isEmpty ? 0 : 340)
        }
    }

    // MARK: A group

    /// A group's items, each with the arrow that takes it out. On the macOS menu bar a group is only its items together.
    private var group: some View {
        let strips = state.strips, slots = pick.bar == .top ? strips.top.map { Array($0.values.joined()) } : strips.menu
        let entries = slots?.first { $0.item == pick.item }?.entries ?? []
        return Group {
            row(state.name(pick.item)) {
                ForEach(entries, id: \.item) { entry in
                    let name = state.engine.barSources.itemName(entry)
                    HStack(spacing: 8) {
                        if state.draws(entry) || entry.extensionID != nil { MenuBarFace(entry: entry, state: state).allowsHitTesting(false).accessibilityHidden(true) } else { Text(name).styleText(\.caption) }
                        Button { state.ungroup(entry.item) } label: {
                            Image(systemName: "arrow.up").font(.system(size: 9.5, weight: .semibold)).foregroundStyle(style.color(\.text2)).frame(width: 18, height: 22).contentShape(.rect)
                        }
                        .buttonStyle(.plain).help("Take \(name) out of the group").accessibilityLabel("Take \(name) out of the group")
                    }
                    .padding(.leading, 12).padding(.trailing, 6).frame(height: 34)
                    .background(style.color(\.sunken), in: .rect(cornerRadius: 7)).overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(style.color(\.line)) }
                }
                let joining = state.target.map { if case .group = $0 { true } else { false } } ?? false
                Text("Drop here").styleText(\.caption).foregroundStyle(style.color(\.text3)).padding(.horizontal, 12).frame(height: 34)
                    .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(style.color(joining ? \.accent : \.line3), style: StrokeStyle(lineWidth: 1, dash: [3, 2])) }
            }
            rule
            HStack(spacing: 12) {
                Text("\(Image(systemName: "arrow.up")) The arrow takes an item out of the group. It stays on the bar.").styleText(\.caption).foregroundStyle(style.color(\.text3))
                Spacer(minLength: 16)
                Button("Ungroup") { state.ungroup(nil, group: pick.item) }.buttonStyle(InstrumentButtonStyle())
            }
            .padding(.vertical, 10).frame(minHeight: 54)
        }
    }
}

/// A small picture to pick: ringed while it is the one set.
struct MenuBarTile<Content: View>: View {
    @Environment(\.style) private var style
    let on: Bool
    let label: String
    let act: () -> Void
    @ViewBuilder let content: () -> Content

    var body: some View {
        Button(action: act) {
            content().allowsHitTesting(false).fixedSize().foregroundStyle(style.color(on ? \.text : \.text2))
                .padding(.horizontal, 12).frame(minWidth: 44).frame(height: 34)
                .background(style.color(\.sunken), in: .rect(cornerRadius: 7))
                .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(style.color(on ? \.accent : \.line), lineWidth: on ? 2 : 1) }
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore).accessibilityLabel(label)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton).accessibilityAction { act() }
    }
}

// MARK: - Popups

/// Other apps' notifications as Pilot's cards: off by default, nothing runs until it is on.
struct MenuBarNotifications: View {
    @Environment(\.style) private var style
    let done: () -> Void

    var body: some View {
        @Bindable var settings = NotificationSettings.shared
        let placement = settings.placement
        VStack(alignment: .leading, spacing: 14) {
            Label("Notifications", systemImage: "bell").styleText(\.title).foregroundStyle(style.color(\.text))
            VStack(alignment: .leading, spacing: 12) {
                Toggle("Show other apps' notifications in Pilot", isOn: $settings.enabled)
                    .toggleStyle(.pilotSwitchRow(info: "Pilot reads each notification that macOS shows, through \(AccessPage.current.name). It shows its own card in the place you pick in Show in, and a bell with a list of what arrived. The list stays on this Mac, also when Pilot restarts, and is never sent anywhere. Turning this off deletes it, but macOS keeps its own copy. Notices from macOS itself, like an app using your screen, show too. Do Not Disturb still keeps them quiet. A macOS update can break this, because it depends on how Notification Center is built."))
                style.color(\.line).frame(height: 1)
                Toggle("Hide macOS's own banner", isOn: $settings.hideMacBanners)
                    .toggleStyle(.pilotSwitchRow(info: "Moves the macOS banner off the screen while Pilot shows its card. You don't lose anything, because the notification is still in Notification Center. If Pilot can't do everything a notification offers, like a reply, you still get the macOS banner."))
                    .disabled(!settings.enabled)
            }
            .padding(12).overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(style.color(\.line)) }
            if settings.enabled {
                title("Show in", Self.showInInfo)
                HStack(spacing: 10) {
                    // Dock only while Pilot's dock is on; a saved Dock reads and acts as Top bar meanwhile (Q284).
                    ForEach(settings.choices, id: \.self) { way in picture(way, on: settings.shownChoice == way) { settings.showIn = way } }
                }
                if settings.showIn != .floating, placement == .floating {
                    Text("Pilot's top bar is off, so your notifications show floating. Turn on the top bar to change that.").styleText(\.caption).foregroundStyle(style.color(\.text3)).fixedSize(horizontal: false, vertical: true)
                }
                if placement == .floating {
                    HStack { title("Layer", Self.layerInfo); Spacer(); Segments(selection: $settings.layer, options: NotificationSettings.Layer.allCases.map { ($0, $0.label) }, label: "Layer") }
                }
            }
            Button("Done", action: done).keyboardShortcut(.defaultAction).buttonStyle(InstrumentButtonStyle(kind: .primary)).frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(width: 400).padding(16)
    }

    private func title(_ words: String, _ info: String) -> some View {
        HStack(spacing: 6) { Text(words).styleText(\.strong).foregroundStyle(style.color(\.text)); InfoMark(text: info) }
    }

    /// Where the bell and its card stand on a screen.
    private func picture(_ way: NotificationSettings.ShowIn, on: Bool, act: @escaping () -> Void) -> some View {
        Button(action: act) {
            VStack(spacing: 7) {
                Canvas { context, size in
                    if let desk = DockDesk.shared.small { context.draw(Image(nsImage: desk), in: CGRect(x: 0, y: 0, width: size.width, height: size.width * desk.size.height / desk.size.width)) }
                    let panel = GraphicsContext.Shading.color(style.color(\.panel)), edge = GraphicsContext.Shading.color(style.color(\.line2))
                    func box(_ rect: CGRect, _ radius: CGFloat) {
                        let path = Path(roundedRect: rect, cornerRadius: radius)
                        context.fill(path, with: panel)
                        context.stroke(path, with: edge)
                    }
                    /// An arrived card: its app, its title and its words.
                    func card(_ x: CGFloat, _ y: CGFloat) {
                        box(CGRect(x: x, y: y, width: 74, height: 28), 6)
                        context.fill(Path(roundedRect: CGRect(x: x + 6, y: y + 7, width: 14, height: 14), cornerRadius: 3.5), with: .color(.green))
                        context.fill(Path(roundedRect: CGRect(x: x + 26, y: y + 9, width: 28, height: 3), cornerRadius: 1.5), with: .color(style.color(\.text)))
                        context.fill(Path(roundedRect: CGRect(x: x + 26, y: y + 16, width: 40, height: 3), cornerRadius: 1.5), with: .color(style.color(\.text3)))
                    }
                    func bell(_ x: CGFloat, _ y: CGFloat) {
                        context.draw(Text(Image(systemName: "bell")).font(.system(size: 9)).foregroundStyle(style.color(\.text)), at: CGPoint(x: x, y: y))
                    }
                    let right = size.width - 80, middle = size.width / 2
                    switch way {
                    case .floating:
                        box(CGRect(x: size.width - 24, y: 12, width: 18, height: 18), 9)
                        bell(size.width - 15, 21)
                        card(right, 36)
                    case .topBar:
                        box(CGRect(x: -4, y: -4, width: size.width + 8, height: 19), 0)
                        bell(size.width - 30, 8)
                        card(right, 20)
                    case .dock:
                        box(CGRect(x: middle - 42, y: size.height - 21, width: 84, height: 16), 5)
                        for i in 0..<5 { context.fill(Path(roundedRect: CGRect(x: middle - 37 + CGFloat(i) * 12, y: size.height - 17.5, width: 9, height: 9), cornerRadius: 2.5), with: .color(style.color(\.text3))) }
                        bell(middle + 33, size.height - 13)
                        card(right, size.height - 54)
                    }
                }
                .frame(height: 96).background(style.color(\.sunken)).clipShape(.rect(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(style.color(on ? \.accent : \.imageOutline), lineWidth: on ? 2 : 1) }
                Text(way.label).styleText(on ? \.strong : \.body).foregroundStyle(style.color(on ? \.text : \.text2))
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain).accessibilityLabel("Show in: \(way.label)").accessibilityAddTraits(on ? .isSelected : [])
    }

    private static let showInInfo = "Floating shows a bell you can drag, and each card pops up beside it. Top bar puts a bell in Pilot's top bar "
        + "with the number of new ones. Each card drops down from it, and a click shows what arrived. Dock works while Pilot's dock is on. It puts the same "
        + "bell at the end of the dock, and each card pops up over it."
    private static let layerInfo = "Above apps keeps the bell and its list on top of every window. Below apps puts them on the desktop, behind every "
        + "window, like widgets. A new card still pops up on top for as long as it shows."
}

/// The preset's sizes: its defaults are the bar.
struct MenuBarSizes: View {
    @Environment(\.style) private var style
    let store: BarItemsStore
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Sizes").styleText(\.title).foregroundStyle(style.color(\.text))
            if let preset = store.settings.preset {
                // Attached keeps no top margin. Each row reads the preset again: another choice can clear it under this popup.
                ForEach(BarItemsStore.geometryFields.filter { $0.0 != "topMargin" || !preset.isAttached }, id: \.0) { field in
                    let fine = field.0 == "border", value = store.settings.preset?[keyPath: field.2] ?? 0
                    Stepper(value: Binding(get: { value }, set: { set in attempt { try store.setGeometry(field.0, value: set) } }), in: BarPresetConfiguration.ranges[field.0]!, step: fine ? 0.5 : 1) {
                        HStack { Text(field.1); Spacer(); Text(String(format: fine ? "%.1f pt" : "%.0f pt", value)).monospacedDigit().foregroundStyle(style.color(\.text2)) }.styleText(\.body)
                    }
                }
                Button("Reset sizes") { attempt { try store.choosePreset(preset.preset.rawValue) } }.buttonStyle(InstrumentButtonStyle())
            }
            if let problem { Text(problem).styleText(\.caption).foregroundStyle(style.color(\.problem)) }
        }
        .disabled(Look.shared.themePressing)
        .frame(width: 240).padding(16)
    }

    private func attempt(_ change: () throws -> Void) {
        do { try change(); problem = nil } catch { problem = String(describing: error) }
    }
}

/// Asks before the bar is emptied or put back to its defaults.
struct MenuBarResetBox: View {
    @Environment(\.style) private var style
    let reset: BarReset
    let placement: BarPlacement
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(reset.question(placement)).styleText(\.title).foregroundStyle(style.color(\.text))
            Text(reset.message(placement)).styleText(\.body).foregroundStyle(style.color(\.text2))
            HStack(spacing: 8) {
                Button(reset.button, role: .destructive) { answer(true) }
                Button("Cancel") { answer(false) }.keyboardShortcut(.cancelAction)
            }
        }
        .fixedSize(horizontal: false, vertical: true).frame(width: 300, alignment: .leading).padding(16)
    }
}
