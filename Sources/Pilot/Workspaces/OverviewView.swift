import PilotCore
import SwiftUI

/// The workspace overview, look B "Desks" (design round pilot-workspace-overview, 2026-12-21): each workspace a small
/// picture of its desk along the top, its number and name under it; the shown one ringed, the one Sven is on with its
/// number filled in; the shown workspace's windows where Pilot tiled them, spaced apart, each named on a plate in its
/// corner, the selected one ringed in the accent and its plate turned. Typing opens the field at the strip's end,
/// dims what does not match and counts each desk's matches; a window held over a desk grows it, shows the slot it will
/// take and reads "Move to <name>".
struct OverviewView: View {
    @Environment(\.ink) private var ink
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var model: OverviewController
    @FocusState private var typing: Bool

    static let space = "overview"

    var body: some View {
        let size = model.size, desk = model.shownDesk
        let frames = model.deskFrames
        let spread = model.spread()
        ZStack(alignment: .topLeading) {
            ink.background.contentShape(Rectangle()).onTapGesture { model.close() }
            ForEach(Array(zip(model.desks, frames)), id: \.0.id) { item, frame in
                DeskView(model: model, desk: item, frame: frame)
            }
            if let last = frames.last { field(after: last) }
            if let desk {
                ForEach(desk.windows) { window in
                    if let rect = spread[window.id] { tile(window, rect, inFront: model.selected == window.id && covered(window.id, rect, by: desk.windows, in: spread)) }
                }
                if desk.windows.isEmpty, desk.workspace != model.focused { empty(desk, below: frames) }
            }
            if let id = model.selected, model.drag == nil, let rect = spread[id] { ring(rect) }
            if let drag = model.drag, let window = desk?.windows.first(where: { $0.id == drag.id }), let rect = spread[drag.id] {
                // The held window, small, hanging down and left of the pointer, so the desk's words stay in sight.
                let scale = min(1, 220 / max(rect.width, 1)), w = rect.width * scale, h = rect.height * scale
                OverviewFace(window: window, pictures: model.pictures, size: CGSize(width: w, height: h))
                    .position(x: drag.at.x - w / 2 + 12, y: drag.at.y + h / 2 - 12)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .coordinateSpace(name: Self.space)
        .task { typing = true }
    }

    /// The selection's ring: over every tile, so a window floating on the selected one hides none of it. It glides to
    /// the next window, and starts anew on another workspace.
    private func ring(_ rect: CGRect) -> some View {
        RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(ink.accent, lineWidth: 5)
            .frame(width: rect.width + 20, height: rect.height + 20)
            .position(x: rect.midX, y: rect.midY)
            .allowsHitTesting(false).accessibilityHidden(true)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: rect)
            .id(model.shown)
    }

    /// Whether a later window's tile hides all of this one (a stack): selected, it then comes to the front.
    private func covered(_ id: Int, _ rect: CGRect, by windows: [OverviewWindow], in spread: [Int: CGRect]) -> Bool {
        windows.drop { $0.id != id }.dropFirst().contains { spread[$0.id]?.contains(rect) == true }
    }

    /// ⌘ and a number showed a workspace with no windows.
    private func empty(_ desk: OverviewDesk, below frames: [CGRect]) -> some View {
        let area = OverviewController.mainArea(below: frames, in: model.size)
        return Text("No windows on \(desk.name). Press Return to go there.").font(ink.system(17, weight: .medium)).foregroundStyle(ink.text2)
            .position(x: area.midX, y: area.midY)
    }

    private func tile(_ window: OverviewWindow, _ rect: CGRect, inFront: Bool) -> some View {
        let selected = model.selected == window.id
        let held = model.drag?.id == window.id
        let lit = window.matches(model.filter)
        return ZStack(alignment: .bottomLeading) {
            if held {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(ink.line3, style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
            } else {
                OverviewFace(window: window, pictures: model.pictures, size: rect.size)
                OverviewPlate(window: window, selected: selected).padding(10)
            }
        }
        .frame(width: rect.width, height: rect.height)
        .opacity(lit ? 1 : 0.28)
        .contentShape(Rectangle())
        .onTapGesture { model.focus(window.id) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(window.spoken)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.focus(window.id) }
        .accessibilityActions {
            // The drag's move, without a pointer: one action per other desk.
            ForEach(model.desks.filter { $0.workspace != model.shown }) { desk in
                Button("Move to \(desk.name)") { Task { await model.move(window.id, to: desk.workspace) } }
            }
        }
        .gesture(DragGesture(minimumDistance: 6, coordinateSpace: .named(Self.space))
            .onChanged { model.dragged(window.id, to: $0.location) }
            .onEnded { _ in model.dropped() })
        .position(x: rect.midX, y: rect.midY)
        .zIndex(inFront ? 1 : 0)
        .animation(.easeOut(duration: 0.16), value: lit)
    }

    /// The filter: it opens at the strip's end once a key is typed (Interior.dev's expanding search), with the matches.
    private func field(after desk: CGRect) -> some View {
        let shown = !model.filter.isEmpty
        let count = model.desks.reduce(0) { $0 + $1.matches(model.filter) }
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(ink.system(15, weight: .medium)).foregroundStyle(ink.muted)
            TextField("Find a window", text: $model.filter).textFieldStyle(.plain).font(ink.system(18, weight: .medium))
                .foregroundStyle(ink.text).focused($typing)
            Text(count == 1 ? "1 window" : "\(count) windows").font(ink.system(13)).foregroundStyle(ink.muted).fixedSize()
        }
        .padding(.horizontal, 16)
        .frame(width: OverviewController.fieldWidth, height: 52)
        .background(ink.raised, in: shape)
        .overlay { shape.strokeBorder(ink.line2, lineWidth: 1) }
        .opacity(shown ? 1 : 0)
        .scaleEffect(x: shown || reduceMotion ? 1 : 0.94, anchor: .leading)
        .allowsHitTesting(shown)
        .position(x: desk.maxX + OverviewController.deskGap + OverviewController.fieldWidth / 2, y: desk.midY)
        .animation(.easeOut(duration: 0.18), value: shown)
    }
}

/// One desk: its windows as small pictures in their tiles, its number and name under it; ringed while its windows show,
/// its number filled in when it is the workspace Sven is on; grown, with the slot a held window takes, while one is over it.
private struct DeskView: View {
    @Environment(\.ink) private var ink
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: OverviewController
    let desk: OverviewDesk
    let frame: CGRect

    var body: some View {
        let current = desk.workspace == model.shown, here = desk.workspace == model.focused, over = model.target == desk.workspace && !current
        let filtering = !model.filter.isEmpty, matches = desk.matches(model.filter)
        let landing = over ? model.landing : nil
        let places = landing?.places ?? desk.places
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        let grown = over && !reduceMotion ? 1.08 : 1
        VStack(spacing: 14) {
            ZStack(alignment: .topLeading) {
                shape.fill(ink.raised)
                ForEach(desk.windows) { window in
                    if let unit = places[window.id] {
                        let r = Self.place(unit, in: frame.size)
                        OverviewFace(window: window, pictures: model.pictures, size: r.size, small: true)
                            .opacity(filtering && !window.matches(model.filter) ? 0.25 : 1)
                            .position(x: r.midX, y: r.midY)
                    }
                }
                if let slot = landing?.slot {
                    let r = Self.place(slot, in: frame.size)
                    RoundedRectangle(cornerRadius: 4, style: .continuous).fill(ink.text.opacity(0.18))
                        .overlay { RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(ink.text.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 3])) }
                        .frame(width: r.width, height: r.height).position(x: r.midX, y: r.midY)
                }
            }
            .frame(width: frame.width, height: frame.height)
            .clipShape(shape)
            .overlay { shape.strokeBorder(over ? ink.text : ink.line2, lineWidth: over ? 2 : 1) }
            .overlay {
                // Off the desk's edge: a ring on a white window's own edge would not show.
                if current { RoundedRectangle(cornerRadius: 13, style: .continuous).strokeBorder(ink.text, lineWidth: 2.5).padding(-6) }
            }
            .opacity(filtering && matches == 0 && !current ? 0.4 : 1)
            .scaleEffect(grown, anchor: .center)
            .contentShape(shape)
            .onTapGesture { model.go(desk.workspace) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(here ? "\(desk.spoken), the workspace you are on" : desk.spoken)
            .accessibilityAddTraits(current ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { model.go(desk.workspace) }
            let room = OverviewController.labelRoom(frame)
            HStack(spacing: 8) {
                OverviewCap(text: desk.workspace, filled: here)
                // Too little room between desks for a name: the number alone, so neighbours' labels never meet.
                if room >= OverviewController.nameRoom {
                    Text(over ? "Move to \(desk.name)" : desk.name)
                        .font(ink.system(over ? 15 : 14, weight: current || over ? .semibold : .medium))
                        .foregroundStyle(filtering && matches == 0 ? ink.muted : ink.text).lineLimit(1).truncationMode(.tail)
                }
                if filtering && matches > 0 { OverviewCap(text: "\(matches)", strong: true) }
            }
            .shelfLabel()
            .frame(maxWidth: room)
            .offset(y: over ? frame.height * 0.04 : 0)
        }
        .frame(width: OverviewController.labelRoom(frame))
        .position(x: frame.midX, y: frame.minY + (frame.height + 14 + 24) / 2)
        .animation(.easeOut(duration: 0.14), value: over)
    }

    /// A unit rect in a desk of `size`, a point in from each neighbour.
    static func place(_ unit: CGRect, in size: CGSize) -> CGRect {
        OverviewDesk.lay(unit, in: CGRect(origin: .zero, size: size)).insetBy(dx: 1.5, dy: 1.5)
    }
}

/// A workspace's number or a count, as Instrument's small key: mono on the raised fill, a line round it; filled with the
/// text's colour for the workspace Sven is on.
private struct OverviewCap: View {
    @Environment(\.ink) private var ink
    let text: String
    var strong = false
    var filled = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        Text(text).font(ink.themeMono(11, weight: .medium)).foregroundStyle(filled ? ink.background : strong ? ink.text : ink.text2)
            .padding(.horizontal, 6).frame(minWidth: 22, minHeight: 20)
            .background(filled ? ink.text : strong ? ink.selected : ink.raised, in: shape)
            .overlay { shape.strokeBorder(ink.line2, lineWidth: 1) }
    }
}

/// A window's name on its tile: the app's icon, its name and the window's title, on a dark plate, turned light (dark on
/// a light theme) on the selected one.
private struct OverviewPlate: View {
    @Environment(\.ink) private var ink
    let window: OverviewWindow
    let selected: Bool

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(spacing: 8) {
            AppIcon(name: window.appName, bundle: window.bundleId, size: 20)
            Text(window.appName).font(ink.system(13, weight: .semibold)).foregroundStyle(selected ? ink.background : ink.text).fixedSize()
            if !window.title.isEmpty {
                Text(window.title).font(ink.system(13)).foregroundStyle(selected ? ink.background.opacity(0.75) : ink.text2).lineLimit(1)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(selected ? ink.text : ink.background.opacity(0.88), in: shape)
        .overlay { shape.strokeBorder(ink.line2, lineWidth: 1) }
        .frame(maxWidth: 520, alignment: .leading)
    }
}

/// One window's face: its still, top first and rounding as the window does, or its app's icon and title on the raised
/// fill while it has none (no Screen Recording, or the still not in yet).
struct OverviewFace: View {
    @Environment(\.style) private var style
    let window: OverviewWindow
    let pictures: OverviewPictures
    let size: CGSize
    /// On a desk: the icon alone, smaller, and no shadow.
    var small = false

    var body: some View {
        let image = pictures.image(of: window.id)
        let radius = image == nil ? (small ? 3 : style.radii.card) : max(small ? 2 : 4, pictures.corner(of: window.id) * size.width)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        Group {
            if let image {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).antialiased(true).aspectRatio(contentMode: .fill)
            } else {
                VStack(spacing: 6) {
                    AppIcon(name: window.appName, bundle: window.bundleId, size: small ? min(18, size.height * 0.5) : 48)
                    if !small {
                        Text(window.title.isEmpty ? window.appName : window.title)
                            .font(style.font(\.caption, size: 13)).foregroundStyle(style.color(\.text2)).lineLimit(2)
                            .multilineTextAlignment(.center).padding(.horizontal, 12)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(style.color(small ? \.raised : \.panel))
            }
        }
        .frame(width: max(1, size.width), height: max(1, size.height), alignment: .top)
        .clipShape(shape)
        .overlay { shape.strokeBorder(style.dark ? Color.white.opacity(0.14) : Color.black.opacity(0.12), lineWidth: 1) }
        .background { if !small { shape.fill(.black).shadow(color: .black.opacity(0.5), radius: 14, y: 8) } }
    }
}
