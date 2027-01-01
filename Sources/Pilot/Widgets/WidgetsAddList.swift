import PilotCore
import SwiftUI

/// The Widgets page's list to add from (Sven, 2026-11-15, Q252 B; grouped 2026-11-22): every widget, Pilot's then yours,
/// in two columns once the panel is wide, each a row with its preview (as it will look; its icon until the previews
/// load), what it shows, how many are placed, its trust and Add; Add puts it on the map's display (on its first free
/// cells). Its menu holds Duplicate to edit, and for yours Show folder and Uninstall. Then the catalogue's (Q512): each
/// widget not installed, or newer there, with Get (or Update), as the Extensions page's Get rows say it; Get installs it
/// locked, adds it and opens its Edit widget sheet.
struct WidgetsAddList: View {
    @Environment(\.ink) private var ink
    let model: WidgetsPageModel
    var previews: WidgetPreviews = .shared
    var catalogue: WidgetCatalogueModel = .shared
    let add: (Widget) -> Void
    var get: (ExtensionCatalogue.WidgetEntry) -> Void = { _ in }

    /// Two columns from a panel this wide.
    private static let columns = [GridItem(.adaptive(minimum: 400), spacing: 24, alignment: .top)]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Click Add to put one on the map, in the first free spot.").font(ink.ui(12)).foregroundStyle(ink.text2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                newWidget
            }
            .padding(.bottom, 6)
            group("Pilot's", ReadyWidgets.all)
            if !model.installed.isEmpty || !model.broken.isEmpty {
                group("Yours", model.installed)
                ForEach(model.broken, id: \.folder) { broken in
                    BlockRow {
                        Chip(text: "doesn't read")
                        Text("\(broken.folder): \(broken.why)").font(ink.ui(11.5)).foregroundStyle(ink.text2).lineLimit(2)
                    }
                }
            }
            // Read only once the page opens it: a render, which reads nothing, draws no catalogue.
            if catalogue.load != .idle { catalogueGroup }
        }
    }

    /// The catalogue's label and its rows; "Reading…" while it is read, or why it is out of reach and Try again.
    @ViewBuilder private var catalogueGroup: some View {
        let offered = catalogue.widgets.map { ($0, catalogue.standing(of: $0)) }.filter { $0.1 != .installed }
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Catalogue").font(ink.ui(12, .semibold)).foregroundStyle(ink.text2).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 6)
                if catalogue.load == .loading { Text("Reading…").font(ink.ui(11)).foregroundStyle(ink.muted) }
            }
            .padding(.top, 14).padding(.bottom, 4)
            switch catalogue.load {
            case .idle, .loading: EmptyView()
            case .failed(let why):
                VStack(alignment: .leading, spacing: 8) {
                    Text("Pilot can't reach the catalogue right now.").font(ink.ui(12.5, .medium)).foregroundStyle(ink.text)
                    FinePrint(text: ExtensionsPageView.why(why))
                    Button("Try again") { Task { await catalogue.open(refresh: true) } }.buttonStyle(.pilot)
                }
                .padding(.vertical, 6)
            case .loaded:
                rows { ForEach(offered, id: \.0.id) { catalogueRow($0.0, update: $0.1 == .update) } }
                if offered.isEmpty {
                    Text("You have every widget in the catalogue.").font(ink.ui(12)).foregroundStyle(ink.muted).padding(.vertical, 6)
                }
                FinePrint(text: "Pilot reads this from \(ExtensionCatalogue.home), only while this page is open. Widgets from it are locked until you trust them.")
                    .padding(.top, 8)
            }
        }
    }

    private func catalogueRow(_ entry: ExtensionCatalogue.WidgetEntry, update: Bool) -> some View {
        BlockRow(first: true) {
            HStack(spacing: 12) {
                EmojiTile(emoji: entry.icon ?? "▦", size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title).font(ink.ui(12.5, .semibold)).foregroundStyle(ink.text).lineLimit(1)
                    if !entry.description.isEmpty {
                        Text(entry.description).font(ink.ui(11)).foregroundStyle(ink.text2).lineLimit(2).help(entry.description)
                    }
                    Text(catalogue.failures[entry.id].map { "Not installed: \($0)" } ?? entry.does)
                        .font(ink.ui(11)).foregroundStyle(ink.muted).lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let busy = catalogue.busy[entry.id] {
                ProgressView().controlSize(.small).help(busy).accessibilityLabel("\(busy) \(entry.title)")
            } else {
                Button(update ? "Update" : "Get") { get(entry) }.buttonStyle(.pilot)
                    .help(update ? "Updates \(entry.title) to \(entry.version). It is locked until you trust it again" : "Installs \(entry.title) \(entry.version), puts it on the desktop and opens its settings. It is locked until you trust it")
            }
        }
        .padding(.vertical, 2).overlay(alignment: .top) { InstrumentRule() }
    }

    /// A group's quiet label, then its rows, built as they scroll in (page-switch-3: the list was 47 of a first visit's
    /// 79 ms in a debug build).
    private func group(_ title: String, _ widgets: [Widget]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(ink.ui(12, .semibold)).foregroundStyle(ink.text2).padding(.top, 14).padding(.bottom, 4)
                .accessibilityAddTraits(.isHeader)
            rows { ForEach(widgets, id: \.id) { row($0) } }
        }
    }

    /// A heading's rows in the columns that fit. Each draws a line along its very top, and a column's first stands right
    /// under the heading, so that line is cut off. Sideways a focused button keeps room for its ring.
    private func rows(@ViewBuilder _ content: () -> some View) -> some View {
        LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 0, content: content)
            .padding(.horizontal, 6).padding(.top, BarEdge.lined ? 0 : -1).clipped().padding(.horizontal, -6)
    }

    private func row(_ widget: Widget) -> some View {
        let ready = ReadyWidgets.isReady(widget.id)
        let trust = model.trust[widget.id]
        let placed = model.placed(widget.id)
        return BlockRow(first: true) {
            // The preview and its words as one part, so a row short of room keeps them together.
            HStack(spacing: 12) {
                thumbnail(widget)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        // Its own icon beside its name: the small previews alone look alike.
                        Text(widget.icon).font(.system(size: 13)).accessibilityHidden(true)
                        Text(widget.title).font(ink.ui(12.5, .semibold)).foregroundStyle(ink.text).lineLimit(1)
                        if placed > 0 {
                            HStack(spacing: 2) {
                                Image(systemName: "checkmark").font(.system(size: 9, weight: .bold))
                                if placed > 1 { Text("\(placed)").font(ink.mono(10.5)) }
                            }
                            .foregroundStyle(ink.text2)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("On the desktop \(placed) times")
                        }
                    }
                    if let description = widget.description {
                        Text(description).font(ink.ui(11)).foregroundStyle(ink.text2).lineLimit(2).help(description)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            WidgetsTrust(trust: ready ? nil : trust)
            if !ready, trust == .locked, WidgetAsks.runsOnShow(widget) || WidgetAsks.acts(widget) {
                Button("Trust…") { model.asking = widget.id }.buttonStyle(.pilot).help("Shows what this widget can do, and then you can trust it")
            }
            Button("Add") { add(widget) }.buttonStyle(.pilot)
                .help(placed > 0 ? "Put another one on the desktop, in the first free spot" : "Put it on the desktop, in the first free spot")
            Menu {
                Button("Duplicate to edit") { model.duplicate(widget) }
                if !ready {
                    Button("Show folder") { model.showFolder(widget) }
                    Divider()
                    Button("Uninstall…", role: .destructive) { model.uninstalling = widget.id }
                }
            } label: { Image(systemName: "ellipsis") }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .accessibilityLabel("More for \(widget.title)")
        }
        .padding(.vertical, 2).overlay(alignment: .top) { InstrumentRule() }
    }

    /// The widget as it will look, small; its icon on the theme's wallpaper colours until the previews load.
    @ViewBuilder private func thumbnail(_ widget: Widget) -> some View {
        Group {
            if let tile = previews.models[widget.id] {
                WidgetPreview(widget: widget, model: tile, shot: previews.shots[widget.id], height: 54)
            } else {
                WidgetPreview.ground(Look.shared.theme)
                    .overlay { Text(widget.icon).font(.system(size: 18)) }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .frame(width: 84, height: 54)
        .accessibilityHidden(true)
    }

    /// Every way to a widget of your own, in one menu: the AI chat, the builder, an import, the folder.
    private var newWidget: some View {
        Menu {
            Button("Create with AI") { AIChatPanel.shared.show(typing: WidgetMaker.command + " ") }
                .help("Opens the AI chat with /widget already typed. Describe the widget, or paste or drop a picture of one")
            Button("New widget…") { model.building = true }.help("Pick a look and where the data comes from, without AI")
            Button("Import…") { model.chooseFolder() }.help("Import a widget folder or .zip, or drop one on this page")
            Divider()
            Button("Show folder") { model.showFolder() }
        } label: {
            Label("New widget", systemImage: "plus")
        }
        .menuStyle(.button).buttonStyle(.pilot).fixedSize()
    }
}
