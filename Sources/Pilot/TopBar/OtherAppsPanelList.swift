import AppKit
import PilotCore
import SwiftUI

/// Launcher list (spec dropdown-panel T6, design round B): the Hyper+Space menu's search line and rows, for finding apps
/// by typing. Sections News, Recently used, All in the chosen sort, then In the bar; while typing, one flat list, an app in
/// the bar marked. The picked row shows its key; the foot names the keys, the sort and the grid or list switch.
struct OtherAppsList: View {
    @Environment(\.style) private var style
    /// The room under the chevron, so a long list scrolls rather than running off the screen.
    @Environment(\.barPopoverRoom) private var room
    let model: OtherAppsPanelModel

    var body: some View {
        let sections = model.sections
        let picked = sections.flatMap(\.apps).dropFirst(model.selection).first
        KitPopover(width: 420, inset: 0) {
            OtherAppsFilter(model: model, placeholder: "Search menu bar apps")
                .padding(.horizontal, 8).padding(.vertical, 4)
            EdgeRule()
            if sections.isEmpty {
                Text(model.emptyText)
                    .font(style.font(\.caption)).foregroundStyle(style.color(\.text3))
                    .frame(maxWidth: .infinity, minHeight: 80)
            } else {
                // The launcher's list (PointerList): the pointer picks a row only while it moves, and the keys scroll the
                // pick into view.
                let pointing = PointerList(track: model.track, name: "otherApps", selection: { model.selection },
                                           hover: { model.selection = $0 }, click: { index in model.selected(at: index).map(model.openMenu) })
                let starts = sections.indices.map { s in sections.prefix(s).reduce(0) { $0 + $1.apps.count } }
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(sections.enumerated()), id: \.offset) { s, section in
                                if !section.title.isEmpty {
                                    InstrumentEyebrow(text: section.title)
                                        .padding(.horizontal, 14).padding(.top, s == 0 ? 6 : 12).padding(.bottom, 4)
                                }
                                ForEach(Array(section.apps.enumerated()), id: \.offset) { i, app in
                                    let index = starts[s] + i
                                    OtherAppsListRow(model: model, app: app, selected: index == model.selection)
                                        .id(index).pointerRow(pointing, index)
                                }
                            }
                        }
                        .padding(.horizontal, 6).padding(.vertical, 6)
                    }
                    .frame(maxHeight: min(460, max((room ?? 600) - 140, 160)))
                    .scrollIndicators(.never)
                    .fadesAtEdges()
                .scrollsToSelection(pointing) { Cut.near(proxy, from: $0, to: $1, in: Array(0..<sections.reduce(0) { $0 + $1.apps.count })) }
                }
            }
            EdgeRule()
            OtherAppsFooter(model: model, picked: picked).padding(.horizontal, 14).padding(.vertical, 8)
        }
    }
}

/// One app in the list: its glyph on a raised square, its name, then its news count; picked, on a raised fill ringed in
/// the accent, its Return key named. A click opens its menu (pointerRow), a right-click its actions.
struct OtherAppsListRow: View {
    @Environment(\.style) private var style
    let model: OtherAppsPanelModel
    let app: OtherAppsPanel.App
    let selected: Bool
    @State private var anchor = ScreenAnchor.Box()

    var body: some View {
        HStack(spacing: 10) {
            OtherAppsGlyph(model: model, app: app)
                .frame(width: 26, height: 26)
                .background(style.color(\.raised), in: .rect(cornerRadius: style.radii.control))
            Text(app.name).font(style.font(\.row)).foregroundStyle(style.color(\.text)).lineLimit(1)
            if app.items.count > 1 {
                Text("\(app.items.count) items").font(style.font(\.small)).foregroundStyle(style.color(\.text3)).lineLimit(1)
            }
            // Under its heading the section says it; among typed matches each one does.
            if let note = app.inBar && model.isFiltering ? OtherAppsPanel.inBarTitle : app.hasMenu ? nil : "No icon right now" {
                Text(note).font(style.font(\.small)).foregroundStyle(style.color(\.text3)).lineLimit(1)
            }
            Spacer(minLength: 8)
            OtherAppsNewsMark(news: app.news)
            if selected {
                HStack(spacing: 4) {
                    Kbd(text: "Return", small: true)
                    Text(app.press == .menu ? "Menu" : "Open").font(style.font(\.small)).foregroundStyle(style.color(\.text3))
                }
                .fixedSize()
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 36)
        .background(selected ? style.color(\.raised) : .clear, in: .rect(cornerRadius: style.radii.control))
        .overlay { if selected { RoundedRectangle(cornerRadius: style.radii.control).strokeBorder(style.color(\.accentLine)) } }
        .contentShape(.rect)
        .background(ScreenAnchor(box: anchor, rightClick: { OtherAppsActions.show(model, app, under: anchor.view) }))
        .accessibilityLabel(app.spoken)
    }
}
