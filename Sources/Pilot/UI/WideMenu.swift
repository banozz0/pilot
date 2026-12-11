import AppKit
import PilotCore
import SwiftUI

/// The Hyper+Space menu as Wide draws it (`launcher.look` wide, launcher-familiar; Sven 2026-12-11): the layout people
/// coming from other launchers expect, in Pilot's own art and words. One 750 panel from the first frame: a big search box
/// on top (Pilot's mark, or inside a branch its crumb; the kind Tab shows at its right), the list under it (MenuBody: every
/// row with its icon, its words and its kind at the right, under its heading, the selected one raised), and an action bar
/// at the foot (where Sven is at its left; at its right what Return does and Actions ⌘K). Cmd+K's actions open in
/// MenuBody's panel over the list's bottom right. The rows, keys and actions are Line's: one model, one navigator.
struct WideMenu: View {
    @Environment(\.style) private var style
    @Bindable var model: MenuModel
    let pointer: PointerTrack
    var searchFocused: FocusState<Bool>.Binding
    var actionsFocused: FocusState<Bool>.Binding

    var body: some View {
        let size = model.instrumentSize
        // The Files view previews the selected file beside the list (FilePreviewPane), which narrows by the pane and its rule.
        let list = model.previewsFile ? size.width - FilePreviewPane.width - 1 : size.width
        VStack(spacing: 0) {
            WideSearch(model: model, focused: searchFocused)
            MenuBars(model: model)
            HStack(spacing: 0) {
                Group {
                    if let ask = model.ask {
                        // Ask AI's answer where the rows were (MenuAsk).
                        MenuAskView(ask: ask)
                    } else {
                        MenuBody(model: model, pointer: pointer, actionsFocused: actionsFocused, width: list,
                                 rowHeight: MenuPanelSize.instrumentRow, wide: true)
                    }
                }
                .frame(width: list).frame(maxHeight: .infinity, alignment: .topLeading)
                .clipped()
                // A chip's list over the list's top right, under its chip (MenuChips).
                .overlay(alignment: .topTrailing) { if let chip = model.chip { ChipMenuView(model: model, chip: chip, pointer: pointer).padding(.top, 6).padding(.trailing, 14) } }
                LinePreviewSlot(model: model)
            }
            .frame(maxHeight: .infinity)
            WideFoot(model: model)
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .popSurface(NSEdgeInsetsZero, shadows: false)
        .overlay { RoundedRectangle(cornerRadius: style.radii.pop, style: .continuous).strokeBorder(style.color(\.line2), lineWidth: 1) }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - Search box

/// The search box, 64 pt: Pilot's mark (inside a branch its crumb), what is typed in the theme's search face, the caret
/// in the accent; at its right the kind Tab shows (at the root and a root search), a picker's title, an answer's route,
/// or Emoji's and Translate's chips.
private struct WideSearch: View {
    @Environment(\.style) private var style
    @Bindable var model: MenuModel
    var focused: FocusState<Bool>.Binding

    var body: some View {
        let nav = model.nav
        HStack(spacing: 12) {
            if let branch = nav.path.last, !nav.isList {
                InstrumentCrumb(symbol: InstrumentRowIcon.glyph(of: branch), text: branch.title)
            } else {
                InstrumentMark(size: 18).foregroundStyle(style.color(\.text2))
            }
            ZStack(alignment: .leading) {
                if nav.query.isEmpty {
                    Text(prompt).styleText(\.search).foregroundStyle(style.color(\.text3)).lineLimit(1).allowsHitTesting(false)
                }
                TextField("", text: $model.nav.query).textFieldStyle(.plain).styleText(\.search)
                    .foregroundStyle(style.color(\.text)).tint(style.color(\.accent)).focused(focused)
                    .accessibilityLabel(prompt)
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 18).frame(height: MenuPanelSize.wideSearch)
        .overlay(alignment: .bottom) { InstrumentRule() }
    }

    @ViewBuilder private var trailing: some View {
        let nav = model.nav
        if let ask = model.ask {
            Text(ask.chat.route).styleText(\.caption).foregroundStyle(style.color(\.text3)).lineLimit(1).fixedSize()
        } else if let title = nav.title {
            InstrumentCrumb(text: title)
        } else if model.hasLineChips {
            LineChips(model: model)
        } else if model.atRoot || model.searchingRoot {
            WideKind(model: model)
        }
    }

    /// The root's "Search apps, actions, windows…"; "Filter windows…" over a kind Tab shows; else the menu's own.
    private var prompt: String {
        if model.atRoot { return "Search apps, actions, windows…" }
        if model.searchingRoot, let only = model.nav.only { return "Filter \(MenuModel.title(of: only).lowercased())…" }
        return model.branchPrompt ?? model.prompt
    }
}

/// The kind Tab shows, as a chip at the search box's right: "All kinds", or "Windows 4", then ⇥. A click steps to the
/// next kind as Tab does.
private struct WideKind: View {
    @Environment(\.style) private var style
    @Bindable var model: MenuModel

    var body: some View {
        let only = model.nav.only
        let shape = RoundedRectangle(cornerRadius: style.radii.control, style: .continuous)
        Button { model.show(next(after: only)) } label: {
            HStack(spacing: 6) {
                Text(only.map(MenuModel.title(of:)) ?? "All kinds").foregroundStyle(style.color(only == nil ? \.text2 : \.accentText))
                if let count = ClassicKinds.count(of: only, model) { Text(count).monospacedDigit().foregroundStyle(style.color(\.text3)) }
                Text("⇥").foregroundStyle(style.color(\.text3)).accessibilityHidden(true)
            }
            .styleText(\.caption).lineLimit(1).fixedSize()
            .padding(.horizontal, 9).frame(height: style.points(26))
            .background(only == nil ? .clear : style.color(\.accentSoft), in: shape)
            .overlay { shape.strokeBorder(style.color(\.line2)) }
            .contentShape(shape)
        }
        .buttonStyle(.plain).focusable(false)
        .accessibilityLabel("Showing \(only.map(MenuModel.title(of:)) ?? "all kinds"); Tab for the next kind")
    }

    /// The kind after `kind` in Tab's order (All first), back to All after the last.
    private func next(after kind: MenuEntry.Kind?) -> MenuEntry.Kind? {
        let order = MenuEntry.Kind.tabOrder
        let at = order.firstIndex(of: kind) ?? 0
        return order[(at + 1) % order.count]
    }
}

// MARK: - Action bar

/// The action bar: at its left where Sven is (Pilot › System), or Activity's note; at its right the other keys that matter
/// now, quiet, then what Return does on the selected row and Actions ⌘K when it has any.
private struct WideFoot: View {
    @Environment(\.style) private var style
    @Bindable var model: MenuModel

    var body: some View {
        let (others, main, actions) = hints
        HStack(spacing: 14) {
            if model.nav.branch == .activity, let note = model.footerNote {
                Text(note).foregroundStyle(style.color(\.accentText)).truncationMode(.tail)
            } else {
                place
            }
            Spacer(minLength: 12)
            ForEach(Array(others.prefix(2).enumerated()), id: \.offset) { _, hint in InstrumentHint(hint: hint) }
            if let main { InstrumentHint(hint: main) }
            if let actions {
                Rectangle().fill(style.color(\.line2)).frame(width: 1, height: 16).accessibilityHidden(true)
                InstrumentHint(hint: actions)
            }
        }
        .styleText(\.caption).lineLimit(1)
        .padding(.horizontal, 16)
        .frame(height: MenuPanelSize.wideFoot)
        .background(style.color(\.raised).opacity(0.5))
        .overlay(alignment: .top) { InstrumentRule() }
    }

    /// The model's keys split three ways: Return's, Cmd+K's, and the rest less Escape (it always goes back or closes) and,
    /// at a root search, Tab's (the kind chip says it).
    private var hints: (others: [KeyHint], main: KeyHint?, actions: KeyHint?) {
        let all = model.footer + model.footerCommands
        let main = all.first { $0.key == "↵" }
        let actions = all.first { $0.key == "⌘K" }
        let others = all.filter { hint in
            let key = hint.key.lowercased()
            return hint.key != "↵" && hint.key != "⌘K" && key != "esc" && !(model.searchingRoot && (key == "tab" || key == "⇧tab"))
        }
        return (others, main, actions)
    }

    private var place: some View {
        HStack(spacing: 6) {
            InstrumentMark(size: 13).foregroundStyle(style.color(\.text3))
            Text("Pilot").foregroundStyle(style.color(\.text2))
            ForEach(Array(crumbs.enumerated()), id: \.offset) { _, crumb in
                Text("›").foregroundStyle(style.color(\.text3))
                Text(crumb).foregroundStyle(style.color(\.text3))
            }
        }
        .fixedSize()
    }

    private var crumbs: [String] {
        let nav = model.nav
        if nav.isList { return ["Pick"] }
        if model.ask != nil { return ["Ask AI"] }
        return nav.path.map(\.title)
    }
}
