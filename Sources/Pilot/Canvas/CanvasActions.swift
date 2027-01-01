import AppKit
import PilotCore
import SwiftUI
import UniformTypeIdentifiers

/// The canvas window's actions (spec canvas T7, as SuperCmd's ⌘K list, ideas only): one list, shown at ⌘K over the footer
/// in the launcher's ⌘K look (its key chips, rules and raised row, from InstrumentKit) and in the menu bar's Canvas menu,
/// where their keys work: Copy as image ⇧⌘C, Export image… ⇧⌘E, New canvas ⌘N, Canvases ⌘B, Rename ⌘R, Style…, Show in
/// Finder, Move to Bin ⌘⌫ (in the list only: in the title's field ⌘⌫ deletes the line, never the canvas).
@MainActor
enum CanvasActions {
    struct Item {
        let title: String
        let symbol: String
        /// The key as the list shows it; `menuKey` as the menu bar takes it (nil: the list only).
        let key: String?
        let menuKey: (String, NSEvent.ModifierFlags)?
        let group: Int
        var danger = false
        let action: CanvasWindowController.Action
    }

    static let items: [Item] = [
        Item(title: "Copy as image", symbol: "doc.on.doc", key: "⇧⌘C", menuKey: ("c", [.command, .shift]), group: 0, action: .copyImage),
        Item(title: "Export image…", symbol: "square.and.arrow.up", key: "⇧⌘E", menuKey: ("e", [.command, .shift]), group: 0, action: .exportImage),
        Item(title: "New canvas", symbol: "plus.square", key: "⌘N", menuKey: ("n", [.command]), group: 1, action: .newCanvas),
        Item(title: "Canvases", symbol: "rectangle.stack", key: "⌘B", menuKey: ("b", [.command]), group: 1, action: .canvases),
        Item(title: "Rename", symbol: "pencil", key: "⌘R", menuKey: ("r", [.command]), group: 1, action: .rename),
        Item(title: "Style…", symbol: "paintpalette", key: nil, menuKey: nil, group: 1, action: .styles),
        Item(title: "Show in Finder", symbol: "folder", key: nil, menuKey: nil, group: 2, action: .showInFinder),
        Item(title: "Move to Bin", symbol: "trash", key: "⌘⌫", menuKey: nil, group: 2, danger: true, action: .trash),
    ]

    /// The menu bar's Canvas menu.
    static func menu(for controller: CanvasWindowController) -> NSMenu {
        target.controller = controller
        let menu = NSMenu(title: "Canvas")
        for (index, item) in items.enumerated() {
            if index > 0, item.group != items[index - 1].group { menu.addItem(.separator()) }
            menu.addItem(entry(item.title, item.menuKey, item.action))
        }
        menu.addItem(.separator())
        menu.addItem(entry("Actions…", ("k", [.command]), .actions))
        menu.addItem(NSMenuItem(title: "Close Canvas", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        return menu
    }

    /// Kept while the menu is up: an item's target is weak.
    private static let target = Target()

    private static func entry(_ title: String, _ key: (String, NSEvent.ModifierFlags)?, _ action: CanvasWindowController.Action) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(Target.run(_:)), keyEquivalent: key?.0 ?? "")
        item.keyEquivalentModifierMask = key?.1 ?? []
        item.target = target
        item.representedObject = Box(action)
        return item
    }

    /// Custom's page colours: Pilot's own darks and lights, never another app's palette.
    static let pageColours: [(String, UInt32)] = [
        ("Ink", 0x121318), ("Midnight", 0x1D2A44), ("Forest", 0x1E3328), ("Paper", 0xFAF7F0), ("Mist", 0xE9EEF3), ("Sand", 0xF2E6CF),
    ]

    /// Picture…: a picture as Custom's page, copied into the canvases' pictures/ so the canvas keeps it whatever happens to
    /// the original.
    static func pickPicture(for controller: CanvasWindowController) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: controller.window) { answer in
            guard answer == .OK, let from = panel.url else { return }
            MainActor.assumeIsolated { controller.usePicture(from) }
        }
    }

    private final class Box: NSObject {
        let action: CanvasWindowController.Action
        init(_ action: CanvasWindowController.Action) { self.action = action }
    }

    @MainActor
    private final class Target: NSObject {
        weak var controller: CanvasWindowController?

        @objc func run(_ item: NSMenuItem) {
            guard let box = item.representedObject as? Box else { return }
            controller?.act(box.action)
        }
    }
}

/// The panels over the footer's corner: ⌘K's actions, or Style…'s picker; one at a time, Esc lets either go.
struct CanvasPanels: View {
    let chrome: CanvasChrome
    let act: (CanvasWindowController.Action) -> Void

    var body: some View {
        switch chrome.panel {
        case .actions: CanvasActionsPanel(chrome: chrome, act: act)
        case .style: CanvasStylePanel(chrome: chrome, act: act)
        case nil: EmptyView()
        }
    }
}

/// ⌘K: the actions in the launcher's ⌘K rows (InstrumentActionLine), a rule between groups, a filter line under them
/// ranked as the launcher's is (FuzzyRanker); ↑↓ stop at the ends and Return runs the current one, as the launcher's
/// list does; a click runs one, Esc or ⌘K lets it go.
struct CanvasActionsPanel: View {
    @Environment(\.style) private var style
    let chrome: CanvasChrome
    let act: (CanvasWindowController.Action) -> Void
    @State private var query = ""
    @State private var index = 0
    @FocusState private var focused: Bool

    var body: some View {
        let shown = FuzzyRanker.rank(CanvasActions.items, query: query) { BinWord.searched($0.title) }
        VStack(alignment: .leading, spacing: 0) {
            Text("Canvas").styleText(\.caption).foregroundStyle(style.color(\.text3))
                .padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 4).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) {
                if shown.isEmpty {
                    Text("No action called “\(query)”").styleText(\.caption).foregroundStyle(style.color(\.text3))
                        .frame(maxWidth: .infinity).padding(.vertical, 14)
                }
                ForEach(Array(shown.enumerated()), id: \.element.title) { i, item in
                    if i > 0, item.group != shown[i - 1].group { InstrumentRule().padding(.horizontal, 6).padding(.vertical, 4) }
                    Button { run(item) } label: {
                        InstrumentActionLine(symbol: item.symbol, title: item.title, key: item.key, danger: item.danger, on: i == index)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain).focusable(false)
                }
            }
            .padding(.horizontal, 6).padding(.bottom, 6)
            InstrumentRule()
            HStack(spacing: 8) {
                Image(systemName: "line.3.horizontal.decrease").font(style.font(\.icon)).foregroundStyle(style.color(\.text3))
                    .accessibilityHidden(true)
                TextField("Filter actions…", text: $query, prompt: Text("Filter actions…").foregroundStyle(style.color(\.text3)))
                    .textFieldStyle(.plain).styleText(\.body).foregroundStyle(style.color(\.text)).focused($focused)
                    .onChange(of: query) { index = 0 }
                    .onKeyPress(.upArrow) { index = max(index - 1, 0); return .handled }
                    .onKeyPress(.downArrow) { index = min(index + 1, max(shown.count - 1, 0)); return .handled }
                    .onKeyPress(.escape) { act(.dismiss); return .handled }
                    // ⌘⌫ in the list is Move to Bin, as the list shows it; plain ⌫ edits the filter.
                    .onKeyPress(keys: [.delete]) { press in
                        guard press.modifiers == .command, let trash = CanvasActions.items.first(where: { $0.danger }) else { return .ignored }
                        run(trash)
                        return .handled
                    }
                    .onSubmit { if shown.indices.contains(index) { run(shown[index]) } }
            }
            .padding(.horizontal, 12).frame(height: 38)
        }
        .frame(width: 300)
        .styleSurface(\.pop, fill: \.panel, radius: \.card)
        .onAppear { focused = true }
    }

    private func run(_ item: CanvasActions.Item) {
        chrome.panel = nil
        act(item.action)
    }
}

/// Style…: the three looks as cards, Custom's page colours, its pattern and picture, hand-drawn lines, and Use for new
/// canvases (spec canvas T6). Every pick shows at once; Esc lets it go.
struct CanvasStylePanel: View {
    @Environment(\.style) private var style
    let chrome: CanvasChrome
    let act: (CanvasWindowController.Action) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let now = chrome.style
        VStack(alignment: .leading, spacing: 12) {
            Text("Style").styleText(\.caption).foregroundStyle(style.color(\.text3)).accessibilityAddTraits(.isHeader)
            HStack(spacing: 8) {
                ForEach(CanvasStyle.Look.allCases, id: \.self) { look in
                    Button { act(.style(.preset(look))) } label: { card(look, on: now.look == look) }.buttonStyle(.plain)
                        .accessibilityLabel(look.name).accessibilityAddTraits(now.look == look ? .isSelected : [])
                }
            }
            InstrumentRule()
            Text("Page").styleText(\.caption).foregroundStyle(style.color(\.text3))
            HStack(spacing: 6) {
                ForEach(CanvasActions.pageColours, id: \.1) { name, rgb in
                    let on = now.look == .custom && now.picture == nil && now.ground == rgb
                    Button {
                        var custom = now
                        custom.look = .custom
                        custom.ground = rgb
                        custom.picture = nil
                        act(.style(custom))
                    } label: {
                        // Ringed in the text colour when picked, as the editor's swatches are: the signal keeps its one meaning.
                        Circle().fill(Color(Paint(rgb))).frame(width: 22, height: 22)
                            .overlay { Circle().strokeBorder(style.color(on ? \.text : \.line2), lineWidth: on ? 2 : 1) }
                    }
                    .buttonStyle(.plain).help(name).accessibilityLabel(name).accessibilityAddTraits(on ? .isSelected : [])
                }
                Spacer(minLength: 4)
                Button { act(.picture) } label: { Text("Picture…").styleText(\.caption).foregroundStyle(style.color(\.text2)) }
                    .buttonStyle(.plain)
            }
            InstrumentSegments(options: CanvasStyle.Pattern.allCases.map { ($0, $0.name) }, selection: Binding(get: { now.pattern }, set: { pattern in
                var patterned = now
                patterned.pattern = pattern
                act(.style(patterned))
            }))
            // The kit's switch draws its track alone: the words sit beside it, as Settings' rows put them.
            HStack {
                Text("Hand-drawn lines").styleText(\.body).foregroundStyle(style.color(\.text))
                Spacer()
                Toggle("Hand-drawn lines", isOn: Binding(get: { now.sketchy }, set: { on in
                    var hand = now
                    hand.sketchy = on
                    act(.style(hand))
                }))
                .toggleStyle(InstrumentSwitchStyle(lit: false)).labelsHidden()
            }
            InstrumentRule()
            Button { act(.keepStyle) } label: {
                Text("Use for new canvases").styleText(\.body).foregroundStyle(style.color(\.accentText))
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .frame(width: 300)
        .styleSurface(\.pop, fill: \.panel, radius: \.card)
        .focusable().focused($focused).focusEffectDisabled()
        .onKeyPress(.escape) { act(.dismiss); return .handled }
        .onAppear { focused = true }
    }

    /// A look's card: its page in miniature, a glyph in its ink, its name.
    private func card(_ look: CanvasStyle.Look, on: Bool) -> some View {
        let preset = CanvasStyle.preset(look)
        let shape = RoundedRectangle(cornerRadius: style.radii.control, style: .continuous)
        return VStack(spacing: 6) {
            ZStack {
                shape.fill(Color(Paint(preset.ground)))
                Image(systemName: look == .sketch ? "scribble" : look == .custom ? "paintbrush.pointed" : "pencil.and.outline")
                    .font(.system(size: 16)).foregroundStyle(Color(Paint(preset.ink)))
            }
            .frame(height: 48)
            .overlay { shape.strokeBorder(style.color(on ? \.accentLine : \.line2), lineWidth: on ? 2 : 1) }
            Text(look.name).styleText(\.caption).foregroundStyle(style.color(on ? \.text : \.text2))
        }
        .frame(maxWidth: .infinity)
    }
}
