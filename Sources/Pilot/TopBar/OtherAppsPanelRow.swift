import AppKit
import PilotCore
import SwiftUI

/// Second row (spec dropdown-panel T8, design round C): a row under the bar holding the filter, then each hidden app's
/// glyph (the picked one with its name), the apps shown in the bar after a line, then "Drag up to show in
/// the bar". The least change from the drawer it replaced: an app dragged up onto the bar is kept there.
struct OtherAppsRow: View {
    @Environment(\.style) private var style
    let model: OtherAppsPanelModel

    var body: some View {
        let shown = model.shown, split = model.split(shown)
        let shape = RoundedRectangle(cornerRadius: style.radii.pop, style: .continuous)
        HStack(spacing: 6) {
            OtherAppsFilter(model: model, placeholder: "Filter").frame(width: 190)
            if shown.isEmpty {
                Text(model.emptyText)
                    .font(style.font(\.caption)).foregroundStyle(style.color(\.text3)).padding(.horizontal, 8)
            }
            ForEach(Array(shown.enumerated()), id: \.offset) { i, app in
                if i > 0, i == split { InstrumentRule(vertical: true, length: 22).padding(.horizontal, 4) }
                OtherAppsRowCell(model: model, app: app, selected: i == model.selection) { model.selection = i }
            }
            InstrumentRule(vertical: true, length: 22).padding(.horizontal, 4)
            Text("Drag up to show in the bar").font(style.font(\.small)).foregroundStyle(style.color(\.text3)).lineLimit(1)
                .padding(.horizontal, 10).frame(height: 28)
                .overlay { RoundedRectangle(cornerRadius: style.radii.control).strokeBorder(style.color(\.line2), style: StrokeStyle(lineWidth: 1, dash: [3, 3])) }
        }
        .padding(8)
        .font(style.font(\.body))
        .foregroundStyle(style.color(\.text))
        .background(shape.fill(style.color(\.panel)))
        .overlay { if let ring = style.depth.pop.ring { shape.strokeBorder(Color(ring)) } }
        .clipShape(shape)
        .fixedSize()
        .padding(.top, PopoverMetrics.arrowHeight)
    }
}

/// One app in the row: its glyph, with its name while picked; its news as a dot. A click opens its menu, a right-click
/// its actions, a drag up onto the bar keeps it there.
struct OtherAppsRowCell: View {
    @Environment(\.style) private var style
    let model: OtherAppsPanelModel
    let app: OtherAppsPanel.App
    let selected: Bool
    let hover: () -> Void
    @State private var anchor = ScreenAnchor.Box()
    @State private var lifted = CGSize.zero

    var body: some View {
        Button { model.openMenu(app) } label: {
            HStack(spacing: 6) {
                OtherAppsGlyph(model: model, app: app).frame(height: 18)
                if app.inBar { OtherAppsInBarMark() }
                if selected { Text(app.name).font(style.font(\.caption)).lineLimit(1).fixedSize() }
            }
            .overlay(alignment: .topTrailing) { if app.news.has, !selected { OtherAppsBarDot().offset(x: 3, y: -3) } }
            .padding(.horizontal, selected ? 10 : 7)
            .frame(height: 28)
            .background(selected ? style.color(\.raised) : .clear, in: .rect(cornerRadius: style.radii.control))
            .overlay { if selected { RoundedRectangle(cornerRadius: style.radii.control).strokeBorder(style.color(\.accentLine)) } }
            .overlay(alignment: .topTrailing) { if app.news.has, selected { OtherAppsBarDot().offset(x: -3, y: 3) } }
            .contentShape(.rect)
            .background(ScreenAnchor(box: anchor, rightClick: { OtherAppsActions.show(model, app, under: anchor.view) }))
        }
        .buttonStyle(.plain)
        .offset(lifted)
        .simultaneousGesture(DragGesture(minimumDistance: 6, coordinateSpace: .global)
            // One in the bar already has nowhere to go up to.
            .onChanged { if !app.inBar { lifted = $0.translation } }
            .onEnded { _ in
                lifted = .zero
                // Let go above the row's panel, on the bar: kept there, as `pilot bar keep` keeps it. No drag takes
                // it back: one on the bar moves the whole Other apps item (BarPanelDrag).
                if let panel = anchor.view?.window?.frame, NSEvent.mouseLocation.y > panel.maxY { model.keep(app) }
            })
        .focusable(false)
        .onContinuousHover { if case .active = $0, model.track.moved() { hover() } }
        .help(app.inBar ? app.spoken : app.name)
        .accessibilityLabel(app.spoken)
    }
}
