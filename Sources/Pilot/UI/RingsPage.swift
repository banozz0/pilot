import AppKit
import PilotCore
import SwiftUI
import UniformTypeIdentifiers

/// Extras › Rings (P74, Halo's Settings › Rings; Binds' until Sven on Build 76, then Launcher's until spec extras-page): the rings on the wheel and those for one app on the left, the ring itself
/// in the middle, drawn by the ring's own view, where a click picks a wedge, a second click on a group enters its own ring
/// and a click on the hub goes back up, and the picked wedge on the right: its action, kind and name, its key, then how
/// every ring opens and runs. The Pilot ring and a group filled from the menu are shown as the menu fills them, never
/// edited here.
struct RingsPage: View {
    @Environment(Engine.self) private var engine
    @Environment(\.ink) private var ink
    /// A render's pick, in place of the page's own.
    var shown: Pick?
    /// Opens another place of the window (Binds › Mouse, to catch a button).
    var go: (AppPlace) -> Void = { _ in }
    /// Recording a key for this ring, and a key another action already holds, to replace or leave.
    @State private var recording: String?
    @State private var taken: (ring: String, key: Key, by: String)?
    /// A button whose hold opens something else, asked about before its hold moves to this ring.
    @State private var moving: (ring: String, hold: Hold, from: String)?

    /// A mouse button a ring's hold can go on: its number, what it sends, its mouse, and what its hold opens now.
    struct Hold { var n: Int, sends: Key, device: MouseKeys.Device?, opens: String? }

    /// The ring picked, the groups entered on it (each a place), and the wedge picked on that level.
    struct Pick: Equatable {
        var ring: String?, path: [Int] = [], place: Int?
        var full: [Int]? { place.map { path + [$0] } }
    }

    @State private var pick = Pick()
    /// The ring Delete ring asks about, as `pilot remove rings` asks Allow.
    @State private var deleting: Ring?
    @State private var picking = false
    @State private var query = ""
    /// The switches' states and the role apps, read as the page shows, never on each redraw.
    @State private var states: [String: Bool] = [:]
    @State private var roles: [String: String] = [:]
    /// The actions a wedge may hold, read as the picker opens.
    @State private var choices: [BindsPage.ActionInfo] = []
    /// The menu read as the Pilot ring and menu groups fill, while the page shows.
    @State private var menu: RingMenuSource?
    @FocusState private var searching: Bool

    private var store: RingStore { engine.rings.store }
    private var current: Pick { shown ?? pick }

    var body: some View {
        let rings = store.rings
        let ring = current.ring.flatMap(rings.anyRing(id:)) ?? rings.rings.first
        // One model for the drawn ring and the wedges listed under it, whichever layout fits.
        let model = ring.map(model(_:))
        KitPage {
            ExtraHead(tool: .rings, more: "A mouse button works too.", info: Self.introInfo)
            // Three columns where the wedges' names and keys under the ring have room (the ring is 251; an ideal width keeps
            // its hint line from asking for more). Narrower, the
            // wedge's inspector goes under the ring (B48). In the smallest window, about 350 pt, the rings are a menu over it.
            // Each part is an AnyView: their nested type names cost the program 41 KB otherwise.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 12) {
                    AnyView(list(rings, picked: ring?.id)).frame(width: 204)
                    if let ring, let model {
                        AnyView(preview(ring, model)).frame(minWidth: 420, idealWidth: 420, maxWidth: .infinity)
                        AnyView(inspector(ring, rings)).frame(width: 268)
                    } else {
                        empty
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .top, spacing: 12) {
                        AnyView(list(rings, picked: ring?.id)).frame(width: 204)
                        if let ring, let model { AnyView(preview(ring, model)).frame(minWidth: 420, idealWidth: 420, maxWidth: .infinity) } else { empty }
                    }
                    if let ring { AnyView(inspector(ring, rings)).frame(maxWidth: .infinity) }
                }
                VStack(alignment: .leading, spacing: 12) {
                    AnyView(ringMenu(rings, picked: ring))
                    if let ring, let model {
                        AnyView(preview(ring, model, narrow: true)).frame(minWidth: 300, idealWidth: 300, maxWidth: .infinity)
                        AnyView(inspector(ring, rings)).frame(maxWidth: .infinity)
                    } else {
                        empty
                    }
                }
            }
            .padding(.top, 14)
        }
        .onPageArrive {
            // After the frame that shows the page, once the sound's and the radio's first touch is paid off the main
            // thread (T17: the switches' states took 64 ms on main the first time).
            Task {
                await SetupDevices.firstTouch.value
                states = engine.rings.states()
                roles = engine.rings.roleApps()
                menu = RingMenuSource(engine: engine)
                engine.mouseButtons.findMice()
            }
        }
        .onPageLeave { if recording != nil { stopRecording() } }
        .confirmationDialog("Delete ring \(deleting?.name ?? "")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { ring in
            Button("Delete", role: .destructive) { delete(ring) }
            Button("Cancel", role: .cancel) {}
        } message: { ring in
            Text(Self.deleteNote(ring, engine.binds.store))
        }
    }

    private var empty: some View {
        Text("No ring yet. Make one with New ring.").font(ink.ui(13)).foregroundStyle(ink.muted).frame(maxWidth: .infinity, minHeight: 200)
    }

    static let introInfo = "The ring opens at the pointer, and letting go runs the action. Scroll while it is open for the next ring."

    // MARK: the list

    /// The rings in the list's groups, the empty ones left out; file rings (spec better-rings) are one per kind, opened with
    /// files in hand.
    private static func groups(_ rings: Rings) -> [(title: String, rings: [Ring])] {
        [("On the wheel", rings.rings.filter { $0.app == nil }), ("For apps", rings.rings.filter { $0.app != nil }), ("File rings", rings.fileRings)]
            .filter { !$0.1.isEmpty }
    }

    private func list(_ rings: Rings, picked: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            let groups = Self.groups(rings)
            ForEach(groups, id: \.title) { group in
                heading(group.title).padding(.top, group.title == groups[0].title ? 0 : 12)
                ForEach(group.rings) { ring in row(ring, picked: picked) }
            }
            Button { newRing() } label: {
                HStack(spacing: 9) {
                    Image(systemName: "plus").frame(width: 18).foregroundStyle(ink.muted)
                    Text("New ring").foregroundStyle(ink.text2)
                    Spacer(minLength: 0)
                }
                .font(ink.ui(13)).padding(.horizontal, 10).frame(height: 32).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .padding(.top, 6)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(ink.raised))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(ink.line2, lineWidth: 1))
    }

    /// The list as a menu, where the page has no room for it.
    private func ringMenu(_ rings: Rings, picked: Ring?) -> some View {
        Menu {
            ForEach(Self.groups(rings), id: \.title) { group in
                Section(group.title) { ForEach(group.rings) { ring in Button(ring.name) { pick = Pick(ring: ring.id) } } }
            }
            Divider()
            Button("New ring") { newRing() }
        } label: {
            HStack(spacing: 6) { Text(picked?.name ?? "No ring"); Image(systemName: "chevron.down").font(ink.ui(10)) }
        }
        .menuStyle(.button).buttonStyle(.pilot).fixedSize().accessibilityLabel("Ring")
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(ink.mono(10.5, weight: .medium)).tracking(1.2).textCase(.uppercase).foregroundStyle(ink.muted)
            .padding(.horizontal, 10).padding(.top, 4).padding(.bottom, 4)
    }

    private func row(_ ring: Ring, picked: String?) -> some View {
        let on = ring.id == picked
        return Button { pick = Pick(ring: ring.id) } label: {
            HStack(spacing: 9) {
                if let app = ring.app, let icon = AppsModule.icon(bundle: app) {
                    Image(nsImage: icon).resizable().frame(width: 18, height: 18)
                } else if let kind = ring.files {
                    Image(systemName: kind.symbol).frame(width: 18).foregroundStyle(on ? ink.text : ink.text2)
                } else {
                    Image(systemName: ring.app == nil ? RingLook.symbol(ring.id + ".") : "circle.dashed").frame(width: 18)
                        .foregroundStyle(on ? ink.text : ink.text2)
                }
                Text(ring.name).foregroundStyle(ink.text).lineLimit(1)
                Spacer(minLength: 6)
                Text(ring.menu ? "menu" : "\(ring.count)").font(ink.mono(11.5)).foregroundStyle(ink.muted)
            }
            .font(ink.ui(13)).padding(.horizontal, 10).frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? ink.selection : .clear))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(ring.name), \(ring.count) actions")
    }

    // MARK: the ring

    private func preview(_ ring: Ring, _ model: RingModel, narrow: Bool = false) -> some View {
        let scale = 0.86
        let side = RingGeometry.side * scale
        return VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "circle.dashed").foregroundStyle(ink.text2)
                TextField("Name", text: Binding(get: { ring.name }, set: { name in edit(ring) { $0.name = name } }))
                    .textFieldStyle(.plain).font(ink.ui(14.5, .semibold)).foregroundStyle(ink.text)
                    .disabled(ring.menu)   // the Pilot ring follows the menu, its name too
                Spacer(minLength: 8)
                Text(current.path.isEmpty ? "Click a wedge to change it" : "Click the hub to go back up")
                    .font(ink.ui(12)).foregroundStyle(ink.muted).lineLimit(1).fixedSize(horizontal: !narrow, vertical: false)
                if !ring.menu { more(ring) }
            }
            .padding(.horizontal, 14).frame(height: 46)
            Rectangle().fill(ink.line).frame(height: 1)
            RingView(model: model)
                .scaleEffect(scale)
                .frame(width: side, height: side)
                .contentShape(.rect)
                .gesture(SpatialTapGesture().onEnded { tap in
                    pickWedge(ring, dx: tap.location.x / scale - RingGeometry.side / 2, dy: RingGeometry.side / 2 - tap.location.y / scale)
                })
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)
            AnyView(wedges(ring, faces: model.faces, narrow: narrow))
            Rectangle().fill(ink.line).frame(height: 1)
            (ring.files != nil ? AnyView(fileOpens) : AnyView(opens(ring, narrow: narrow))).padding(.horizontal, 14).frame(height: 46)
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(ink.raised.opacity(0.5)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(ink.line2, lineWidth: 1))
    }

    /// The level's eight wedges under the ring (pages-fill, Sven 2026-11-25), two columns of four, each its place, glyph,
    /// name and key, the picked one lit; a click picks it as a click on its wedge does. One column where it is narrow. Every
    /// key goes under its name where a name would be cut off beside it.
    private func wedges(_ ring: Ring, faces: [RingFace?], narrow: Bool) -> some View {
        VStack(spacing: 0) {
            Rectangle().fill(ink.line).frame(height: 1)
            ViewThatFits(in: .horizontal) {
                AnyView(wedgeGrid(ring, faces, narrow: narrow, under: false))
                AnyView(wedgeGrid(ring, faces, narrow: narrow, under: true))
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
        }
    }

    private func wedgeGrid(_ ring: Ring, _ faces: [RingFace?], narrow: Bool, under: Bool) -> some View {
        Grid(horizontalSpacing: under ? 6 : 18, verticalSpacing: 0) {
            ForEach(0..<(narrow ? 8 : 4), id: \.self) { row in
                GridRow {
                    ForEach(narrow ? [row] : [row, row + 4], id: \.self) { p in
                        wedgeRow(ring, p, faces.indices.contains(p) ? faces[p] : nil, under: under)
                    }
                }
            }
        }
    }

    private func wedgeRow(_ ring: Ring, _ p: Int, _ face: RingFace?, under: Bool) -> some View {
        let picked = current.place == p
        return Button { pick = Pick(ring: ring.id, path: current.path, place: p) } label: {
            HStack(spacing: 10) {
                Text(Self.arrows[p]).font(ink.mono(12)).foregroundStyle(picked ? ink.accentText : ink.muted).frame(width: 14)
                Image(systemName: face?.symbol ?? "circle.dotted").frame(width: 18).foregroundStyle(face == nil ? ink.line2 : ink.text2)
                VStack(alignment: .leading, spacing: 0) {
                    // Under it, a name with no key may take the key's line; one with a key shrinks a little before it is cut.
                    Text(face?.label ?? "Empty").foregroundStyle(face == nil ? ink.muted : ink.text)
                        .lineLimit(under && face?.keys == nil ? 2 : 1).minimumScaleFactor(under ? 0.8 : 1)
                    if under, let keys = face?.keys { Text(keys).font(ink.mono(10.5)).foregroundStyle(ink.text2).lineLimit(1) }
                }
                if face?.isGroup == true { Image(systemName: "chevron.right").font(ink.ui(10)).foregroundStyle(ink.muted) }
                Spacer(minLength: under ? 0 : 8)
                if !under, let keys = face?.keys { Text(keys).font(ink.mono(11.5)).foregroundStyle(ink.text2).lineLimit(1).fixedSize() }
            }
            .font(ink.ui(13)).padding(.horizontal, 8).frame(height: under ? 38 : 34)
            .background(picked ? ink.selected : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel([Self.compass[p].lowercased(), face?.label ?? "Empty", face?.keys].compactMap(\.self).joined(separator: ", "))
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    /// The ring as the menu draws it, on the level entered, the picked wedge lit.
    private func model(_ ring: Ring) -> RingModel {
        let expand: RingSession.Expand = { [menu] in menu?.wedges($0) ?? [] }
        var session = RingSession(wheel: [ring], expand: expand)
        session.pick(path: current.path, place: current.place, expand: expand)
        return engine.rings.model(session, states: states, roles: roles)
    }

    /// A click on the drawn ring: the hub goes back up a level; a wedge is picked, and a group already picked is entered.
    private func pickWedge(_ ring: Ring, dx: Double, dy: Double) {
        let d = (dx * dx + dy * dy).squareRoot()
        guard d >= RingGeometry.hub else { return pick = Pick(ring: ring.id, path: current.path.dropLast()) }
        guard d <= RingGeometry.disc else { return pick = Pick(ring: ring.id, path: current.path) }
        let p = RingGeometry.place(bearing: RingGeometry.bearing(dx: dx, dy: dy))
        var shown = RingSession(wheel: [ring], expand: { [menu] in menu?.wedges($0) ?? [] })
        shown.pick(path: current.path, place: nil, expand: { [menu] in menu?.wedges($0) ?? [] })
        if current.place == p, case .slice(let s)? = shown.places[p], s.isGroup {
            pick = Pick(ring: ring.id, path: current.path + [p])
        } else {
            pick = Pick(ring: ring.id, path: current.path, place: p)
        }
    }

    /// Whether the level picked is written by hand: not the Pilot ring, and no group on the way filled from the menu.
    private func editable(_ ring: Ring) -> Bool {
        !ring.menu && current.path.indices.allSatisfy { ring[path: Array(current.path.prefix($0 + 1))]?.branch == nil }
    }

    /// What opens this ring, set right here (Sven on Build 76): its key, recorded as Binds' editor records one, and each
    /// mouse button whose hold opens it, picked from the buttons Binds › Mouse knows, each with what it sends.
    @ViewBuilder private func opens(_ ring: Ring, narrow: Bool) -> some View {
        let store = engine.binds.store
        let key = store.trigger(for: ring.openID)
        let held = store.mouseBinds.filter { $0.bind.action == ring.openID }
        HStack(spacing: 7) {
            if !narrow { Text("Opens with").foregroundStyle(ink.muted).fixedSize() }
            if recording == ring.id {
                Text("Press a Hyper key…").foregroundStyle(ink.accentText)
                // Esc stops recording here, as in Binds' editor: Record key listens for Hyper keys only, so a plain Esc
                // would reach the app panel and close it (ui-redesign T2 review 1).
                Button("Cancel") { stopRecording() }.buttonStyle(.pilot).keyboardShortcut(.cancelAction)
            } else if let moving, moving.ring == ring.id {
                Text("\(MouseKeys.buttonName(moving.hold.n)) held opens \(moving.from)").foregroundStyle(ink.text).lineLimit(1)
                Button("Use it here") { setHold(ring, moving.hold); self.moving = nil }.buttonStyle(.pilotPrimary)
                Button("Cancel") { self.moving = nil }.buttonStyle(.pilot).keyboardShortcut(.cancelAction)
            } else if let taken, taken.ring == ring.id {
                Text("\(taken.key.label) already runs \(engine.action(taken.by)?.label ?? taken.by)").foregroundStyle(ink.text).lineLimit(1)
                Button("Use it") { engine.binds.replace(ring.openID, with: taken.key); self.taken = nil }.buttonStyle(.pilotPrimary)
                Button("Cancel") { self.taken = nil }.buttonStyle(.pilot).keyboardShortcut(.cancelAction)
            } else {
                if let key {
                    Kbd(text: key.label, small: true)
                    Button { engine.clearShownKey(ring.openID) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(ink.muted).accessibilityLabel("Remove \(key.label)")
                } else {
                    Button("Record key") { record(ring) }.buttonStyle(.pilot)
                }
                ForEach(held, id: \.trigger) { b in
                    Kbd(text: MouseKeys.plain(b.trigger).label, small: true)
                    Text("held").foregroundStyle(ink.muted)
                    Button { engine.binds.setMouse(b.trigger, to: nil) } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(ink.muted).accessibilityLabel("Remove \(b.trigger.label)")
                }
                AnyView(holdMenu(ring))
            }
            Spacer(minLength: 0)
        }
        .font(ink.ui(12.5))
    }

    /// A file ring opens with files in hand, never a key or a button's hold.
    private var fileOpens: some View {
        let rings = store.rings
        let ways = [rings.rightClick == .ring ? "Hyper + right-click on a file" : nil,
                    rings.fileDragKey == .off ? nil : "\(rings.fileDragKey == .option ? "⌥" : "Hyper") while you drag one"].compactMap(\.self)
        return HStack(spacing: 7) {
            Text("Opens with").foregroundStyle(ink.muted)
            Text(ways.isEmpty ? "nothing, because both are off below" : ways.joined(separator: ", or ")).foregroundStyle(ink.text).lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(ink.ui(12.5))
    }

    /// Hold a mouse button: each button Binds › Mouse lists, by what it sends (a button, or the key its mouse's own app set
    /// on it), and Catch one… for a button Pilot has not heard yet. A button holds one hold, so picking one moves its hold here.
    private func holdMenu(_ ring: Ring) -> some View {
        let binds = engine.binds.store.mouseBinds
        let rows = MouseButtonsBlocks.rows(binds, found: engine.mouseButtons.found, labels: [:])
        let hyper = MouseButtonsBlocks.hyperRows(binds, plain: rows, labels: [:])
        let buttons: [Hold] = rows.compactMap { row in
            guard let n = row.button else { return nil }
            // What it sends: its own bind's, else its Hyper bind's, else its button number.
            let sends = row.plain ?? hyper.first { $0.button == n }?.trigger.map { Key(keyCode: $0.keyCode, modifiers: $0.modifiers, hyper: false) }
            let opens = binds.first { $0.trigger == row.hold }.map { b in Rings.ringID(inAction: b.bind.action).flatMap { store.rings.ring(id: $0)?.name }
                ?? engine.action(b.bind.action)?.label ?? b.bind.action }
            return Hold(n: n, sends: sends ?? MouseKeys.button(Int64(n - 1)), device: row.device ?? hyper.first { $0.button == n }?.device, opens: opens)
        }
        return Menu {
            ForEach(buttons, id: \.n) { b in
                // Its hold's own ring named, so a pick that moves it is never a surprise.
                Button("\(MouseKeys.buttonName(b.n)) held (sends \(MouseKeys.sends(b.sends)))" + (b.opens.map { " · opens \($0)" } ?? "")) {
                    if let from = b.opens, from != ring.name { moving = (ring.id, b, from) } else { setHold(ring, b) }
                }
            }
            Divider()
            Button("Catch another button in \(AppPlace(.mouse).path)…") { go(AppPlace(.mouse)) }
        } label: {
            Label("Hold a mouse button", systemImage: "computermouse")
        }
        .menuStyle(.button).buttonStyle(.pilot).fixedSize()
    }

    /// The button's hold opens this ring; a button holds one hold, so one it opened before is let go.
    private func setHold(_ ring: Ring, _ b: Hold) {
        engine.binds.setMouse(MouseKeys.hold(b.sends), to: ring.openID, device: b.device, button: b.n)
    }

    /// Record key: the next Hyper key binds this ring, as Binds' editor's Record does; a key another action holds asks.
    private func record(_ ring: Ring) {
        recording = ring.id
        taken = nil
        let id = ring.openID, ringID = ring.id, binds = engine.binds
        engine.recordKey(onlyHyper: true) { key in
            // After the tap callback returned.
            Task { @MainActor in
                recording = nil
                engine.recordKey(nil)
                do throws(BindStore.BindError) { try binds.set(id, to: key) } catch {
                    if case .triggerTaken(let k, let by) = error { taken = (ringID, k, by) }
                }
            }
        }
    }

    private func stopRecording() {
        recording = nil
        engine.recordKey(nil)
    }

    private func more(_ ring: Ring) -> some View {
        Menu {
            if let kind = ring.files {
                Button("Reset to Pilot's") { store.change { $0.put(FileTools.standard(kind, id: ring.id)) } }
            } else if ring.app == nil {
                Button("Only for one app…") { chooseApp(ring) }
            } else {
                Button("For every app") { edit(ring) { $0.app = nil } }
            }
            // A file ring is reset, never deleted: each kind keeps one.
            if ring.files == nil {
                Divider()
                Button("Delete ring…", role: .destructive) { deleting = ring }
            }
        } label: {
            Image(systemName: "ellipsis").foregroundStyle(ink.muted).frame(width: 26, height: 26).contentShape(.rect)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("More for \(ring.name)")
    }

    // MARK: the wedge

    private func inspector(_ ring: Ring, _ rings: Rings) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !editable(ring) {
                Text(ring.menu ? "Pilot ring" : "From the menu").font(ink.ui(14, .semibold)).foregroundStyle(ink.text).padding(.horizontal, 14).frame(height: 46)
                Rectangle().fill(ink.line).frame(height: 1)
                Text("This ring follows the Hyper+Space menu. Each branch of the menu is a group, and its ring is filled when you open it. "
                     + "Anything that needs typing is left out. You can hide or reorder branches in Launcher › Your menu. Click a group again to look inside.")
                    .font(ink.ui(12.5)).foregroundStyle(ink.muted).fixedSize(horizontal: false, vertical: true).padding(14)
            } else if let full = current.full {
                let p = full[full.count - 1]
                let slice = ring[path: full]
                HStack(spacing: 8) {
                    Text("\(Self.arrows[p]) \(Self.compass[p])").font(ink.mono(11.5, weight: .medium)).tracking(1).foregroundStyle(ink.accentText)
                    Text(current.path.isEmpty ? (slice?.isGroup == true ? "Group" : "Wedge")
                         : "In \(ring[path: current.path]?.label ?? "the group")")
                        .font(ink.ui(14, .semibold)).foregroundStyle(ink.text).lineLimit(1)
                }
                .padding(.horizontal, 14).frame(height: 46)
                Rectangle().fill(ink.line).frame(height: 1)
                AnyView(wedge(ring, full, slice)).padding(14)
            } else {
                Text("Wedge").font(ink.ui(14, .semibold)).foregroundStyle(ink.text).padding(.horizontal, 14).frame(height: 46)
                Rectangle().fill(ink.line).frame(height: 1)
                Text("Click a wedge on the ring to pick what it runs. To open a group, click it again.")
                    .font(ink.ui(12.5)).foregroundStyle(ink.muted).fixedSize(horizontal: false, vertical: true).padding(14)
            }
            Rectangle().fill(ink.line).frame(height: 1)
            AnyView(behaviour(rings)).padding(14)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(ink.raised))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(ink.line2, lineWidth: 1))
    }

    static let compass = ["NORTH", "NORTH-EAST", "EAST", "SOUTH-EAST", "SOUTH", "SOUTH-WEST", "WEST", "NORTH-WEST"]
    static let arrows = ["↑", "↗", "→", "↘", "↓", "↙", "←", "↖"]

    @ViewBuilder private func wedge(_ ring: Ring, _ path: [Int], _ slice: RingSlice?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if slice?.isGroup != true {
                field("Action") {
                    Button { query = ""; choices = actionChoices(ring); picking = true } label: {
                        HStack(spacing: 8) {
                            if let id = slice?.action { Image(systemName: Self.symbol(id)).foregroundStyle(ink.text2).frame(width: 16) }
                            Text(slice?.action.flatMap { label($0) } ?? slice?.action ?? (ring.files == nil ? "Pick an action" : "Pick a file tool"))
                                .foregroundStyle(slice == nil ? ink.muted : ink.text).lineLimit(1)
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(ink.muted)
                        }
                        .font(ink.ui(13)).padding(.horizontal, 10).frame(height: 32)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(ink.well))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(ink.line2, lineWidth: 1))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $picking, arrowEdge: .leading) { actionPicker(ring, path) }
                }
            }
            if slice != nil {
                field("Kind") {
                    Picker("Kind", selection: Binding(get: { slice?.kind ?? .action }, set: { setKind($0, ring, path) })) {
                        Text("Action").tag(RingSlice.Kind.action)
                        if ring.files == nil { Text("Switch").tag(RingSlice.Kind.switch) }
                        Text("Group").tag(RingSlice.Kind.group)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
                field(slice?.isGroup == true ? "Name" : "Label on the ring") {
                    TextField(slice?.action.flatMap { label($0) } ?? "Group", text: Binding(
                        get: { slice?.label ?? "" },
                        set: { label in change(ring, path) { $0?.label = label.isEmpty ? nil : label } }))
                        .textFieldStyle(.roundedBorder).font(ink.ui(13))
                }
                if let id = slice?.action, ring.files == nil {
                    HStack {
                        Text("Also on the keyboard").font(ink.ui(12.5)).foregroundStyle(ink.text2)
                        Spacer(minLength: 8)
                        if let key = engine.binds.store.trigger(for: id) { Kbd(text: key.label, small: true) }
                        else { Text("No key").font(ink.ui(12)).foregroundStyle(ink.muted) }
                    }
                }
                if let branch = slice?.branch {
                    Text("Shows what is in the \(MenuBranch(id: branch)?.title ?? branch) branch of the menu when you open it.").font(ink.ui(12)).foregroundStyle(ink.muted)
                        .fixedSize(horizontal: false, vertical: true)
                } else if slice?.isGroup == true {
                    Text("Click it again on the ring to open its own ring. There you pick what goes in it, and that can be more groups.").font(ink.ui(12)).foregroundStyle(ink.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button("Empty this wedge") { change(ring, path) { $0 = nil } }.buttonStyle(.pilot)
            }
        }
    }

    /// What a wedge may hold: on a file ring the file tools its kind takes, on any other every action no typing needs.
    private func actionChoices(_ ring: Ring) -> [BindsPage.ActionInfo] {
        guard let kind = ring.files else { return engine.bindActions.filter { !Rings.needsTyping($0.id) } }
        return FileTools.offered(for: kind).map { BindsPage.ActionInfo(id: $0.id, label: $0.title, module: "files") }
    }

    private func label(_ id: String) -> String? { FileTools.tool(id)?.title ?? engine.action(id)?.label }

    static func symbol(_ id: String) -> String { FileTools.tool(id)?.symbol ?? RingLook.symbol(id) }

    private func field(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(ink.ui(12)).foregroundStyle(ink.text2)
            content()
        }
    }

    /// Every action a wedge may hold (none that asks for typing), searched as the bind editor's list is.
    private func actionPicker(_ ring: Ring, _ path: [Int]) -> some View {
        let actions = MouseButtonsBlocks.choices(choices, search: query)
        return VStack(alignment: .leading, spacing: 8) {
            SearchBox(prompt: "Search actions", text: $query, focused: $searching)
                .onAppear { searching = true }
                .onSubmit { if let first = actions.first { setAction(first.id, ring, path) } }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(actions.enumerated()), id: \.element.id) { i, a in
                        if i == 0 || actions[i - 1].module != a.module { PartHeading(text: Abilities.title(a.module)).padding(.horizontal, 8) }
                        Button { setAction(a.id, ring, path) } label: {
                            HStack(spacing: 8) {
                                Image(systemName: Self.symbol(a.id)).foregroundStyle(ink.text2).frame(width: 16)
                                Text(a.label).foregroundStyle(ink.text).lineLimit(1)
                                Spacer(minLength: 8)
                            }
                            .font(ink.ui(12.5)).padding(.horizontal, 8).frame(height: 28)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(i == 0 ? ink.selection : .clear))
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                    if actions.isEmpty { Text("No action matches.").font(ink.ui(12)).foregroundStyle(ink.muted).padding(8) }
                }
            }
            .frame(height: 300)
        }
        .padding(12).frame(width: 300)
    }

    // MARK: how rings behave

    private func behaviour(_ rings: Rings) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Toggle("Hide names on the ring", isOn: Binding(get: { rings.hideNames }, set: { on in store.change { $0.hideNames = on } }))
                .toggleStyle(.pilotSwitchRow)
            VStack(alignment: .leading, spacing: 6) {
                Toggle("Flick and let go runs it", isOn: Binding(get: { rings.flickRuns }, set: { on in store.change { $0.flickRuns = on } }))
                    .toggleStyle(.pilotSwitchRow)
                Text("When this is off, you point and then click. A wedge also runs on click while the ring is open.").font(ink.ui(12)).foregroundStyle(ink.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HoldAfterRow()
            // File rings' two ways in (spec better-rings, Q1 and Q2).
            Picker("Right-click on a file", selection: Binding(get: { rings.rightClick }, set: { v in store.change { $0.rightClick = v } })) {
                Text("Ring").tag(Rings.RightClick.ring)
                Text("List").tag(Rings.RightClick.list)
            }
            VStack(alignment: .leading, spacing: 6) {
                Picker("Key while dragging", selection: Binding(get: { rings.fileDragKey }, set: { v in store.change { $0.fileDragKey = v } })) {
                    Text("⌥ Option").tag(Rings.DragKey.option)
                    Text("Hyper").tag(Rings.DragKey.hyper)
                    Text("Off").tag(Rings.DragKey.off)
                }
                Text("Start dragging a file, then press the key. If you hold ⌥ before you click, you still move the window.").font(ink.ui(12)).foregroundStyle(ink.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(ink.ui(12.5))
    }

    // MARK: edits

    private func edit(_ ring: Ring, _ change: (inout Ring) -> Void) {
        var next = ring
        change(&next)
        store.change { $0.put(next) }
    }

    /// The wedge at `path` changed in place.
    private func change(_ ring: Ring, _ path: [Int], _ change: (inout RingSlice?) -> Void) {
        edit(ring) { r in change(&r[path: path]) }
    }

    private func setAction(_ id: String, _ ring: Ring, _ path: [Int]) {
        picking = false
        change(ring, path) { slice in
            let kind: RingSlice.Kind = slice?.kind == .switch ? .switch : .action
            slice = RingSlice(id, kind: kind, label: slice?.isGroup == true ? nil : slice?.label)
        }
    }

    private func setKind(_ kind: RingSlice.Kind, _ ring: Ring, _ path: [Int]) {
        change(ring, path) { slice in
            switch kind {
            case .group: slice = .group(slice?.label ?? "Group", [])
            case .action, .switch:
                if let action = slice?.action { slice = RingSlice(action, kind: kind, label: slice?.label) } else { slice = nil }
            }
        }
    }

    private func newRing() {
        var id = ""
        store.change { rings in
            id = rings.freeID(for: "New ring")
            rings.rings.append(Ring(id: id, name: "New ring", slices: []))
        }
        pick = Pick(ring: id)
    }

    /// What Delete ring's question says goes with it: the wedges, and the key and button holds that open it.
    static func deleteNote(_ ring: Ring, _ store: BindStore) -> String {
        let opens = (store.trigger(for: ring.openID).map { [$0.label] } ?? []) + store.mouseBinds.filter { $0.bind.action == ring.openID }.map(\.trigger.label)
        return opens.isEmpty ? "This deletes its wedges too." : "This deletes its wedges too, and what opens it: \(opens.joined(separator: ", "))."
    }

    /// Its key and each button's hold that opened it go with it (Engine.deleteRing).
    private func delete(_ ring: Ring) {
        engine.deleteRing(ring.id)
        pick = Pick()
    }

    /// Only for one app: picked from the Applications folder, the ring opens first while that app is in front.
    private func chooseApp(_ ring: Ring) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Use this app"
        guard panel.runModal() == .OK, let url = panel.url, let bundle = Bundle(url: url)?.bundleIdentifier else { return }
        edit(ring) { $0.app = bundle }
    }
}

/// Hold after (P74): how long a mouse button bound to a ring stays down before the ring opens, shared by Extras › Rings
/// and Binds › Mouse.
struct HoldAfterRow: View {
    @Environment(Engine.self) private var engine
    @Environment(\.ink) private var ink

    var body: some View {
        let store = engine.rings.store
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Hold after").font(ink.ui(12.5)).foregroundStyle(ink.text)
                Text("A shorter press is a normal click").font(ink.ui(11.5)).foregroundStyle(ink.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Text("\(store.rings.holdAfter) ms").font(ink.mono(12)).foregroundStyle(ink.text).monospacedDigit()
            Stepper("Hold after", value: Binding(get: { store.rings.holdAfter }, set: { ms in store.change { $0.holdAfter = ms } }),
                    in: Rings.holdRange, step: 20)
                .labelsHidden()
        }
    }
}
