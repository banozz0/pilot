import AppKit
import SwiftUI
import PilotCore

/// Tiling (design round 4 section 7, card agent-bo-95422897): the gaps with a live preview, the always-float lists, the
/// Alt+drag modifier (card agent-bo-95422930) and the focused window's border (page map, Sven
/// 2026-10-17). Each workspace's monitor and the swipe between workspaces moved to the Workspaces page (Sven's Q207 page
/// map). Every block change goes to Pilot's tiler at once.
struct TilingSettingsView: View {
    @Environment(Engine.self) private var engine

    var body: some View {
        TilingBody(block: engine.pilotBlock, settings: engine.settings)
    }
}

/// The Tiling tab on its stores, so a test draws it without an engine.
struct TilingBody: View {
    @Environment(\.ink) private var ink
    let block: PilotBlockStore
    let settings: PilotSettings
    /// The apps Always float lists; renders pass their own, the app reads them when the block appears.
    var apps: [(name: String, bundle: String)]? = nil
    /// The Look the Focused window block binds to; a render passes its own.
    var look: Look = .shared

    var body: some View {
        // The focused window whole and the mouse and motion (pages round 4, Sven's Q98; pages-fill), and what always floats as
        // one short card, its apps and window titles in a popup (Sven, 2026-12-29, Q872).
        KitLanding {
            KitPage {
                tilingSwitch
                // The window in front (a place, `focusedWindow`): its border beside the gaps; Shake to dim is in Extras.
                if ink.isInstrument {
                    InstrumentPair {
                        gaps
                    } right: {
                        FocusedWindowBlock(look: look, place: .focusedBorder)
                    }
                    .id(AppSection.focusedWindow)
                } else {
                    gaps
                    FocusedWindowBlock(look: look, place: .focusedBorder).id(AppSection.focusedWindow)
                }
                AlwaysFloatCard(block: block, apps: apps).id(AppSection.floatApps)
                mouse.id(AppSection.motion)
                if let error = block.lastError { FinePrint(text: error, color: ink.red).padding(.top, 12) }
            }
        }
    }

    /// What Tiling's switch does, its ⓘ's words.
    static let tilingInfo = "Places your windows next to each other for you. You also get workspaces and the keys that move windows. When this is off, Pilot doesn't tile, move or resize any window."

    /// What Focus follows mouse does, its ⓘ's words.
    static let focusFollowsMouseInfo = "Rest the pointer on a window and it becomes the active one, as if you clicked it. The border moves to it too. This doesn't happen while you hold a mouse button or have a menu open, or when you point at the menu bar, a bar, the Dock or the desktop."

    /// The one switch for the whole tiler (Sven, 2026-11-18): off for a new install.
    private var tilingSwitch: some View {
        @Bindable var settings = settings
        return KitBlock(title: "Tiling", symbol: "rectangle.split.2x1") {
            BlockRow(first: true) { Toggle("Tile windows", isOn: $settings.tiling).toggleStyle(.pilotSwitchRow(info: Self.tilingInfo)) }
        }
    }

    private var gaps: some View {
        KitBlock(title: "Gaps", symbol: "rectangle.split.3x1", fill: true) {
            Kbd(text: "Hyper+Shift+Backspace")
        } content: {
            GapsEditor(block: block, look: look)
        }
    }

    /// Hidden since spec scrolling-layout T8 (Sven's Q43, 2026-10-12: widths fit the window count, one glide), kept to come
    /// back; the block's scrolling keys still decode.
    private var scrolling: some View {
        KitBlock(title: "Scrolling", symbol: "rectangle.split.3x1.fill") {
            InfoMark(text: "In the Scrolling layout, the windows of a workspace are columns in one long row. Press Hyper+← or → to scroll through them.")
        } content: {
            ScrollingEditor(block: block)
        }
    }

    private var mouse: some View {
        @Bindable var settings = settings
        return KitBlock(title: AppSection.motion.title, symbol: "cursorarrow.motionlines", fill: true) {
            // The zoom box's key is greyed here, its tip naming Extras › Zoom box, where its own row greys this one (spec zoom-box).
            BlockRow(first: true) {
                MouseDragSection.keyRow($settings.dragModifier, MouseDragSection.label, tip: MouseDragSection.dragTip, other: settings.zoomModifier, zoom: false)
            }
            BlockRow {
                Toggle("Focus follows mouse", isOn: $settings.focusFollowsMouse).toggleStyle(.pilotSwitchRow(info: Self.focusFollowsMouseInfo))
            }
            BlockRow {
                Toggle("Animate windows", isOn: block.binding(\.glide))
                    .toggleStyle(.pilotSwitchRow(info: "Tiled windows slide to their new place in less than a fifth of a second. With Reduce Motion or Low Power Mode on, they jump there."))
            }
        }
    }
}

/// Tiling's Always float apps (C8): one row per app with its Float switch, and what a switch writes.
@MainActor enum FloatApps {
    struct Row: Identifiable, Equatable {
        let name: String
        /// Nil for a name from before C8 that no app on this Mac answers to, matched by name.
        let bundle: String?
        let floats: Bool
        var id: String { bundle ?? Self.id(name: name) }
        static func id(name: String) -> String { "name:" + name }
    }

    /// `apps` with their switch, plus a floated id none of them has and every float name; those matching `query` (the name
    /// as the app picker matches it, or the bundle id), by name.
    static func rows(apps: [(name: String, bundle: String)], block: PilotBlock, query: String) -> [Row] {
        let ids = Set(block.floatAppIds), listed = Set(apps.map(\.bundle))
        let all = apps.map { Row(name: $0.name, bundle: $0.bundle, floats: ids.contains($0.bundle)) }
            + block.floatAppIds.filter { !listed.contains($0) }.map { Row(name: AppsModule.displayName($0), bundle: $0, floats: true) }
            + block.floatApps.map { Row(name: $0, bundle: nil, floats: true) }
        let q = query.trimmingCharacters(in: .whitespaces)
        return all.filter { q.isEmpty || FuzzyRanker.score(q, in: $0.name) != nil || $0.bundle?.localizedCaseInsensitiveContains(q) == true }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// A switch: an app by its bundle id, a name from before C8 by its name (off drops it for good).
    static func set(_ row: Row, on: Bool, in block: inout PilotBlock) {
        if let id = row.bundle {
            block.floatAppIds.removeAll { $0 == id }
            if on { block.floatAppIds.append(id) }
        } else {
            block.floatApps.removeAll { $0 == row.name }
            if on { block.floatApps.append(row.name) }
        }
    }
}

/// Gaps on, inner and outer as sliders, and the preview (simplify-pages T27): three windows tiled at those gaps
/// (MiniDesktop), the one in front with the Focused window block's border in its colour and the others dimmed and blurred
/// as its Dim other windows sets. A drag moves the preview at once and changes the block once it rests, so the tiler lays
/// out once per drag rather than once per point.
private struct GapsEditor: View {
    let block: PilotBlockStore
    let look: Look
    @State private var inner: Double?
    @State private var outer: Double?

    var body: some View {
        let shown = (inner: inner ?? Double(block.block.gaps.inner), outer: outer ?? Double(block.block.gaps.outer))
        VStack(alignment: .leading, spacing: 0) {
            MiniDesktop(windows: ["Ghostty", "Zen", "Notes"], inner: block.block.gapsOn ? shown.inner : 0,
                        outer: block.block.gapsOn ? shown.outer : 0, border: look.windowBorder ? look.windowBorderWidth : nil,
                        borderColour: Color(Paint(look.windowBorderColour.resolved(look.theme.accent))),
                        defocus: Defocus.look(strength: look.defocusStrength, dim: look.defocusDim, reduceTransparency: look.reduceTransparency))
                // A 1440 pt screen at 220 pt, the size the gaps picture had, so the front's height is unchanged.
                .frame(width: 220, height: 124).frame(maxWidth: .infinity).padding(.bottom, 6)
            BlockRow {
                Toggle("Gaps on", isOn: block.binding(\.gapsOn))
                    .toggleStyle(.pilotSwitchRow(info: "Adds space between tiled windows and around the edges of the screen. Your sizes are kept while it's off, so they come back when you turn it on again."))
            }
            BlockRow { DraftSlider(title: "Between windows", info: "The space between tiled windows, in points.", label: "Gap between windows", value: shown.inner,
                                   draft: $inner, range: 0...100) }
            BlockRow { DraftSlider(title: "At screen edges", info: "The space between tiled windows and the edges of the screen, in points.", label: "Gap at screen edges",
                                   value: shown.outer, draft: $outer, range: 0...100) }
        }
        .task(id: inner) { await block.settleDraft(inner, \.gaps.inner) { inner = nil } }
        .task(id: outer) { await block.settleDraft(outer, \.gaps.outer) { outer = nil } }
        .onPageLeave { block.writeDraft(inner, \.gaps.inner) {}; block.writeDraft(outer, \.gaps.outer) {} }
    }

}

/// A whole-number slider row whose moves go to a draft, written once it rests (PilotBlockStore.settleDraft), with the
/// value after it.
private struct DraftSlider: View {
    @Environment(\.ink) private var ink
    let title: String
    var info: String? = nil
    let label: String
    let value: Double
    @Binding var draft: Double?
    let range: ClosedRange<Int>
    var unit = ""

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
            if let info { InfoMark(text: info) }
            Spacer()
            KitSlider(value: Binding(get: { value }, set: { draft = $0.rounded() }), range: Double(range.lowerBound)...Double(range.upperBound), step: 1, label: label)
            Text("\(Int(value))\(unit)").font(ink.mono(11.5)).foregroundStyle(ink.text2).fixedSize()
                .frame(width: unit.isEmpty ? 28 : 44, alignment: .trailing)
        }
        .accessibilityValue("\(Int(value))")
    }
}

extension PilotBlockStore {
    /// Writes a slider's resting draft 0.35 s after the last move, then lets the block's value show again: the tiler lays
    /// out once per drag rather than once per point.
    func settleDraft(_ draft: Double?, _ field: WritableKeyPath<PilotBlock, Int> & Sendable, clear: @escaping @MainActor () -> Void) async {
        guard draft != nil, (try? await Task.sleep(for: .milliseconds(350))) != nil else { return }
        writeDraft(draft, field, clear: clear)
    }

    /// Writes a draft now: after the rest, or when the page goes before the rest is over.
    func writeDraft(_ draft: Double?, _ field: WritableKeyPath<PilotBlock, Int> & Sendable, clear: @escaping @MainActor () -> Void) {
        guard let draft else { return }
        let value = Int(draft)
        if block[keyPath: field] != value { edit({ $0[keyPath: field] = value }) { _ in clear() } } else { clear() }
    }
}

/// The scrolling layout's four settings (spec scrolling-layout T4): the widths Hyper+R steps a column through (at least
/// one stays on), a new window's width, the sliver at an open screen edge (a slider, written once it rests) and the speed.
private struct ScrollingEditor: View {
    let block: PilotBlockStore
    @State private var sliver: Double?

    static let widths = PilotBlock.ColumnWidth.allCases.map { (value: $0, title: $0.title) }
    static let speeds = PilotBlock.ScrollSpeed.allCases.map { (value: $0, title: $0.title) }

    var body: some View {
        let picked = block.block.scrolling.widths, shown = sliver ?? Double(block.block.scrolling.sliver)
        VStack(alignment: .leading, spacing: 0) {
            BlockRow(first: true) {
                Text("Widths")
                InfoMark(text: "The widths a column can have, as shares of the screen. Hyper+R gives the active column the next width, and Hyper+Shift+R the one before.")
                Spacer()
                HStack(spacing: 4) {
                    ForEach(Self.widths, id: \.value) { width in
                        let on = picked.contains(width.value)
                        Button { toggle(width.value) } label: { Chip(text: width.title, on: on) }
                            .buttonStyle(.plain).disabled(on && picked.count == 1)
                            .accessibilityLabel("Width \(width.title)").accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
            BlockRow {
                Text("New window")
                InfoMark(text: "How wide a new window opens. It becomes a column to the right of the active one, and the other columns keep their width. If it's the only window, it fills the screen.")
                Spacer()
                Segments(selection: block.binding(\.scrolling.newWidth), options: Self.widths, label: "New window's width")
            }
            BlockRow {
                DraftSlider(title: "Sliver", info: "How much you still see of a column that is off the edge of the screen, so you know there is more. If there is another display on that side, the column hides completely, so nothing shows on the other screen.",
                            label: "Sliver", value: shown, draft: $sliver, range: PilotBlock.Scrolling.sliverRange, unit: " pt")
            }
            BlockRow {
                Text("Scroll speed")
                InfoMark(text: "Smooth takes 350 ms and Fast takes 150 ms. Instant jumps right away. With Reduce Motion on, it always jumps.")
                Spacer()
                Segments(selection: block.binding(\.scrolling.speed), options: Self.speeds, label: "Scroll speed")
            }
        }
        .task(id: sliver) { await block.settleDraft(sliver, \.scrolling.sliver) { sliver = nil } }
        .onPageLeave { block.writeDraft(sliver, \.scrolling.sliver) {} }
    }

    /// A width on or off, kept in the widths' own order, smallest first. The last one on stays: its chip is disabled, and
    /// the edit checks again, since two quick clicks both pass the chip before either edit runs.
    private func toggle(_ width: PilotBlock.ColumnWidth) {
        block.edit { block in
            let on = block.scrolling.widths.contains(width)
            guard !on || block.scrolling.widths.count > 1 else { return }
            block.scrolling.widths = PilotBlock.ColumnWidth.allCases.filter { $0 == width ? !on : block.scrolling.widths.contains($0) }
        }
    }
}

/// The Mouse block's labels and options (cards agent-bo-95422930, agent-bo-95422973), shared with their tests.
enum MouseDragSection {
    static let label = "Drag windows holding"
    static let swipeLabel = "Swipe three fingers between workspaces"
    static let dragTip = "Hold this key and drag anywhere in a window to move it, or right-drag to resize it. Drop a tiled window on another one to swap them."
    static let swipeTip = "Swipe left or right with three fingers on a trackpad to go to the next or previous workspace. If macOS switches between Spaces at the same time, set its swipe to four fingers in System Settings › Trackpad."
    static let options = rows(DragModifier.allCases)
    /// The zoom box's: the same but Hyper (ZoomBoxKey.choices).
    static let zoomOptions = rows(ZoomBoxKey.choices)
    static func rows(_ keys: [DragModifier]) -> [(value: DragModifier, title: String)] { keys.map { (value: $0, title: $0.label) } }
    static let zoomLabel = "Zoom box holding"
    static let zoomTip = "Hold this key and drag a box. What is in the box fills the whole screen, live, which is handy in a presentation. Press Space to freeze it and draw on it. Press Escape or click to zoom out."
    static let tips: [DragModifier: String] = [
        .fn: "Only works on keyboards that send Fn, like Apple's.",
        .hyper: "The key you hold for your binds. While you drag with it, no bind runs.",
    ]

    /// A key held with a drag, drag-to-move's (Tiling) or the zoom box's (Captures): the other row's key greyed, with the
    /// line saying why and where that one is picked.
    @MainActor static func keyRow(_ key: Binding<DragModifier>, _ title: String, tip: String, other: DragModifier, zoom: Bool) -> some View {
        LabelledControls {
            HStack(spacing: 6) { Text(title); InfoMark(text: tip) }
        } controls: {
            HStack(spacing: 6) {
                Segments(selection: key, options: zoom ? zoomOptions : options, label: title,
                         unavailable: other == .off ? [:] : [other: ZoomBoxKey.refusal(other, zoom: zoom)])
                // The picked choice's own line, for the two that need one.
                if let line = tips[key.wrappedValue] { InfoMark(text: line) }
            }
        }
    }
}
