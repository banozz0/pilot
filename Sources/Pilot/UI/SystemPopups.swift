import CoreAudio
import PilotCore
import SwiftUI

/// System › Sound's More… (Sven, 2026-12-29, Q871): every speaker or microphone, each with an eye that hides it from Pilot's
/// lists, and one volume for every speaker.
struct SoundPopup: View {
    @Environment(\.ink) private var ink
    let sound: SetupSound
    let settings: PilotSettings?
    @State private var direction = AudioDirection.output

    var body: some View {
        SettingsPopup(title: "Sound", detail: "Click a device to use it. The eye hides it from Pilot's lists.", size: CGSize(width: 520, height: 440)) {
            Segments(selection: $direction, options: [(.output, "Speakers"), (.input, "Microphones")], label: "Sound devices")
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                ScrollView { devices.padding(8) }.frame(maxHeight: .infinity).blockSurface()
                if let settings {
                    BlockRow(first: true) {
                        Toggle("One volume for every speaker", isOn: Bindable(settings).oneVolume).toggleStyle(.pilotSwitchRow)
                    }
                    .help("When the sound moves to another speaker, it keeps the volume you had. Otherwise each speaker keeps its own.")
                }
                if let problem = sound.problem { FinePrint(text: problem, color: ink.red) }
            }
        }
    }

    private var devices: some View {
        let side = sound.side(direction)
        return VStack(spacing: 2) {
            if side.devices.isEmpty {
                Text(direction == .output ? "No speakers" : "No microphone").foregroundStyle(ink.muted).frame(maxWidth: .infinity, minHeight: 40)
            }
            HidingList(list: .sound(direction), items: side.devices, keys: { $0.keys(among: side.devices) }, name: \.name, inUse: { $0.id == side.current }) { device, _ in
                ChoiceRow(picked: device.id == side.current, title: device.name, detail: device.id == side.current ? "In use" : nil) {
                    sound.pick(device.id, direction)
                } glyph: { Image(systemName: SetupGlyph.device(device.name, input: direction == .input)).font(ink.ui(13)) }
            }
        }
    }
}

/// System › Displays' More…: where the screens sit, then the picked one's resolution, refresh rate, rotation and name in
/// Pilot, and whose screen the brightness keys change.
struct DisplaysPopup: View {
    @Environment(\.ink) private var ink
    let displays: SetupDisplays
    /// Pilot's settings while the brightness keys may be Pilot's.
    let settings: PilotSettings?
    @State private var picked: CGDirectDisplayID?
    @State private var problem: String?

    var body: some View {
        // The one clicked, else the first that is not the main one, as the picture's arrows move that beside it.
        let all = displays.displays, shown = all.first { $0.id == picked } ?? all.first { !$0.main } ?? all.first
        SettingsPopup(title: "Displays", size: CGSize(width: 640, height: all.count > 1 ? 620 : 400)) {
            if all.count > 1, let shown {
                Segments(selection: Binding(get: { shown.id }, set: { picked = $0 }), options: all.map { ($0.id, displays.label($0)) }, label: "Screen")
            }
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                if all.count > 1 {
                    Arrangement(section: displays, picked: $picked).padding(12).blockSurface()
                        .help("Drag a screen to where it stands on your desk, or click it and press an arrow.")
                }
                if let shown {
                    InstrumentBlock { rows(shown) }
                }
                if let problem = problem ?? displays.problem { FinePrint(text: problem, color: ink.red) }
            }
        }
    }

    @ViewBuilder private func rows(_ display: DisplayInfo) -> some View {
        let rates = displays.rates(for: display.id)
        BlockRow(first: true) {
            Text("Resolution")
            Spacer()
            if displays.offersPicker(display.id) {
                Picker("Resolution", selection: Binding(get: { displays.selectedSize(for: display.id) ?? display.mode }, set: { displays.pick($0, for: display.id) })) {
                    ForEach(displays.sizes(for: display.id), id: \.self) { Text($0.sizeLabel).tag($0) }
                }
                .labelsHidden().fixedSize()
            } else { Text(display.mode.sizeLabel).foregroundStyle(ink.muted) }
        }
        if rates.count > 1 {
            BlockRow {
                Text("Refresh rate")
                Spacer()
                Picker("Refresh rate", selection: Binding(get: { displays.selectedRate(for: display.id) ?? display.mode }, set: { displays.pick($0, for: display.id) })) {
                    ForEach(rates, id: \.self) { Text($0.rate ?? "?").tag($0) }
                }
                .labelsHidden().fixedSize()
            }
        }
        PendingMode(displays: displays, display: display.id)
        if displays.canRotate(display.id) {
            BlockRow {
                Text("Rotation")
                Spacer()
                Picker("Rotation", selection: Binding(get: { display.rotation }, set: { rotate(display, to: $0) })) {
                    ForEach(DisplayRotation.degrees, id: \.self) { Text($0 == 0 ? "Standard" : "\($0)°").tag($0) }
                }
                .labelsHidden().fixedSize()
            }
        }
        BlockRow {
            Text("Name in Pilot")
            Spacer()
            DisplayNameField(display: display, displays: displays).id(display.id)
        }
        if let settings {
            BlockRow { Toggle("Brightness keys follow the window", isOn: Bindable(settings).brightnessKeys).toggleStyle(.pilotSwitchRow) }
                .help("Your keyboard's brightness keys change the screen your window is on. Otherwise macOS keeps them.")
        }
    }

    /// Pilot turns the screen, as it keeps the turn when screens come and go, and its tip offers Revert.
    private func rotate(_ display: DisplayInfo, to degrees: Int) {
        problem = nil
        guard PilotFolder.readOnly else { return displays.rotate(display.id, to: degrees) }
        Task {
            do { _ = try await MainApp.press("system", ["display", String(display.id), "--rotate", String(degrees)]); displays.start() }
            catch { problem = error.localizedDescription }
        }
    }
}

/// A new resolution or refresh rate waiting to be kept: it goes back by itself.
struct PendingMode: View {
    let displays: SetupDisplays
    let display: CGDirectDisplayID

    var body: some View {
        if let pending = displays.pending, pending.display == display {
            BlockRow {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("Keep \(pending.new.label)? It goes back in \(pending.secondsLeft(at: context.date)) s.")
                }
                Spacer()
                Button("Go back") { displays.revert() }.buttonStyle(.pilot)
                Button("Keep") { displays.keep() }.buttonStyle(.pilotPrimary)
            }
        }
    }
}

/// A screen's name of your own, shown only in Pilot, kept on Return or as the field is left; empty takes macOS's again.
private struct DisplayNameField: View {
    @Environment(\.ink) private var ink
    let display: DisplayInfo
    let displays: SetupDisplays
    @State private var draft = ""
    @State private var problem: String?
    @FocusState private var focused: Bool

    var body: some View {
        let unique = displays.isUnique(display)
        VStack(alignment: .trailing, spacing: 4) {
            TextField("Name", text: $draft, prompt: Text(display.name)).pilotField().frame(width: 200).focused($focused)
                .accessibilityLabel("Name for \(displays.label(display))").disabled(!unique)
                .help(unique ? "Leave it empty to use macOS's name." : "Two of your screens look the same to macOS, so this one can't have its own name.")
                .onSubmit(save).onChange(of: focused) { if !focused { save() } }.onDisappear(perform: save)
            if let problem { FinePrint(text: problem, color: ink.red) }
        }
        .onAppear { draft = displays.nicknames.nickname(for: display.displayUUID) ?? "" }
    }

    private func save() {
        guard displays.isUnique(display), let uuid = display.displayUUID, draft != displays.nicknames.nickname(for: uuid) ?? "" else { return }
        do { try displays.nicknames.set(draft, for: uuid); problem = nil } catch { problem = String(describing: error) }
    }
}

/// Where the screens sit, as macOS's Displays settings draws them: each a box to scale, the main one with a menu bar
/// along its top. A click picks a screen to move (Sven 2026-10-30), outlined in the accent; the arrows under the picture
/// put it left of, right of, above or below another, the side it is on now lit. With three or more screens a pick says
/// which other. A screen dragged and dropped lands against the nearest free edge (Sven 2026-10-31).
struct Arrangement: View {
    @Environment(\.ink) private var ink
    let section: SetupDisplays
    @Binding var picked: CGDirectDisplayID?
    @State private var other: CGDirectDisplayID?
    /// The card being dragged and how far, in the picture's points.
    @State private var drag: Drag?

    struct Drag: Equatable {
        let display: CGDirectDisplayID
        let by: CGSize
    }

    private var displays: [DisplayInfo] { section.displays }

    var body: some View {
        // The screen to move: the one clicked, else the first that is not the main one; it moves beside the main one,
        // or beside the main's neighbour when it is the main one, unless another was picked.
        let moving = displays.first { $0.id == picked } ?? displays.first { !$0.main } ?? displays[0]
        let others = displays.filter { $0.id != moving.id }
        let anchor = others.first { $0.id == other } ?? others.first { $0.main } ?? others.first
        VStack(spacing: 8) {
            picture(moving: moving.id)
            if let anchor { arrows(moving, anchor, others) }
        }
    }

    private func picture(moving: CGDirectDisplayID) -> some View {
        let union = displays.map(\.frame).reduce(CGRect.null) { $0.union($1) }
        return GeometryReader { space in
            let scale = min(space.size.width / union.width, space.size.height / union.height)
            let offset = CGPoint(x: (space.size.width - union.width * scale) / 2, y: (space.size.height - union.height * scale) / 2)
            ForEach(displays, id: \.id) { display in
                let f = display.frame, name = section.label(display), picked = display.id == moving
                let dragged = drag?.display == display.id ? drag?.by ?? .zero : .zero
                RoundedRectangle(cornerRadius: 4)
                    .fill(picked ? ink.selected : ink.raised)
                    .overlay { RoundedRectangle(cornerRadius: 4).strokeBorder(picked ? ink.accent : ink.line2, lineWidth: picked ? 2 : 1) }
                    .overlay(alignment: .top) {
                        if display.main { UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4).fill(ink.text2.opacity(0.55)).frame(height: 5).padding(picked ? 2 : 1) }
                    }
                    .overlay {
                        VStack(spacing: 3) {
                            Image(systemName: display.rotation == 0 ? "display" : "rectangle.portrait").font(ink.ui(14)).foregroundStyle(picked ? ink.accent : ink.muted)
                            Text(name).font(ink.ui(12).weight(.semibold)).foregroundStyle(picked ? ink.text : ink.text2).help(name)
                            Text(display.mode.sizeLabel).font(ink.mono(10)).foregroundStyle(ink.muted)
                        }
                        .lineLimit(1).minimumScaleFactor(0.7).padding(4)
                    }
                    .frame(width: f.width * scale - 4, height: f.height * scale - 4)
                    .contentShape(.rect)
                    .offset(dragged)
                    .zIndex(dragged == .zero ? 0 : 1)
                    // A press that barely moves is a click, which picks the screen; past 3 points it drags, and the drop
                    // places it, the move scaled back to the screens' points.
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { change in
                            guard hypot(change.translation.width, change.translation.height) >= 3 else { return }
                            if self.picked != display.id { pick(display.id) }
                            drag = Drag(display: display.id, by: change.translation)
                        }
                        .onEnded { end in
                            let moved = hypot(end.translation.width, end.translation.height) >= 3
                            withAnimation(Kit.change) {
                                drag = nil
                                if moved { section.drop(display.id, at: f.offsetBy(dx: end.translation.width / scale, dy: end.translation.height / scale)) } else { pick(display.id) }
                            }
                        })
                    .position(x: offset.x + (f.midX - union.minX) * scale, y: offset.y + (f.midY - union.minY) * scale)
                    .accessibilityAddTraits(picked ? .isSelected : [])
            }
        }
        .frame(height: 190)
        .animation(Kit.change, value: displays.map(\.frame))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Screen arrangement: " + displays.map(section.label).joined(separator: ", "))
    }

    private func pick(_ display: CGDirectDisplayID) {
        withAnimation(Kit.change) { picked = display; if other == display { other = nil } }
    }

    /// "Move 24G1WG4", the four arrows, each named for VoiceOver ("Left of CU34G4Z"), the side it is on lit, a side
    /// that would land on a third screen off, and "beside CU34G4Z"; past two screens, a pick of which other.
    private func arrows(_ moving: DisplayInfo, _ anchor: DisplayInfo, _ others: [DisplayInfo]) -> some View {
        let now = DisplayArrangement.side(of: moving.frame, from: anchor.frame), beside = section.label(anchor)
        return HStack(spacing: 6) {
            Text("Move").font(ink.ui(12.5)).foregroundStyle(ink.text2)
            Text(section.label(moving)).font(ink.ui(12.5, .semibold)).foregroundStyle(ink.accentInk).lineLimit(1)
            Spacer(minLength: 8)
            ForEach(DisplayArrangement.Side.allCases, id: \.self) { side in
                let can = others.count < 2 || section.canMove(moving.id, to: side, of: anchor.id)
                IconButton(symbol: Self.symbol(side), label: "\(side.words.prefix(1).uppercased())\(side.words.dropFirst()) \(beside)",
                           tint: side == now ? ink.accent : nil) { section.move(moving.id, to: side, of: anchor.id) }
                    .disabled(!can).kitDimmed(can)
            }
            if others.count > 1 {
                Text("beside").font(ink.ui(12)).foregroundStyle(ink.muted)
                DropdownField(label: "Beside which screen", options: others.map { (value: $0.id, title: section.label($0)) }, picked: anchor.id) { other = $0 }
                    .frame(width: 150)
            } else {
                Text("beside \(beside)").font(ink.ui(12)).foregroundStyle(ink.muted).lineLimit(1)
            }
        }
    }

    private static func symbol(_ side: DisplayArrangement.Side) -> String {
        switch side {
        case .left: "arrow.left"
        case .right: "arrow.right"
        case .above: "arrow.up"
        case .below: "arrow.down"
        }
    }
}

/// One of Sound's devices: what it is, its name, and the one in use lit with a check.
private struct ChoiceRow<Glyph: View>: View {
    @Environment(\.ink) private var ink
    let picked: Bool
    let title: String
    var detail: String?
    let action: () -> Void
    @ViewBuilder var glyph: Glyph

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: ink.radius(8), style: .continuous)
        Button(action: action) {
            HStack(spacing: 10) {
                glyph.foregroundStyle(picked ? ink.accent : ink.text2).frame(width: 26, height: 26)
                    .background(picked ? ink.accent.opacity(0.14) : ink.background.opacity(0.5), in: shape)
                    .accessibilityHidden(true)
                TitledText(title: Text(title).foregroundStyle(picked ? ink.text : ink.text2), detail: detail)
                Spacer(minLength: 8)
                if picked { Image(systemName: "checkmark").font(ink.ui(11, .bold)).foregroundStyle(ink.accentInk) }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            .background(picked ? ink.selected : .clear, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }
}

/// What a device is, from its name, as a symbol: AirPods, a mouse, a keyboard, the Mac's own speakers, a screen's.
enum SetupGlyph {
    static func device(_ name: String, input: Bool = false) -> String {
        let n = name.lowercased()
        return kinds.first { $0.0.contains { n.contains($0) } }?.1 ?? (input ? "mic" : "hifispeaker")
    }

    private static let kinds: [([String], String)] = [
        (["airpods"], "airpods"), (["headphone", "buds", "wh-", "beats"], "headphones"),
        (["mouse", "mx master", "mx anywhere"], "computermouse"), (["trackpad"], "rectangle.and.hand.point.up.left"),
        (["keyboard", "keychron", "k2", "hhkb"], "keyboard"), (["macbook", "built-in", "internal"], "laptopcomputer"),
        (["tv", "hdmi", "display", "lg ", "dell", "monitor", "4k"], "tv"), (["controller", "dualsense", "xbox"], "gamecontroller"),
        (["watch"], "applewatch"), (["iphone"], "iphone"), (["ipad"], "ipad"),
    ]
}

/// Keep awake's times (GitHub issue 4): the bar menu's chips and For's picks, each with its ×, a field that adds one and
/// Reset while they differ from the shipped ones.
struct KeepAwakeTimesEditor: View {
    typealias Length = KeepAwake.Length
    @Environment(\.ink) private var ink
    let awake: KeepAwake
    @State private var draft = ""
    /// Why the last word typed was refused.
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Flow(spacing: 6, lineSpacing: 6) {
                ForEach(awake.times, id: \.self) { time in
                    Chip(text: time.title, remove: awake.times.count > 1 ? { change(awake.times.filter { $0 != time }) } : nil)
                }
            }
            HStack {
                TextField("Add a time", text: $draft, prompt: Text("Add a time: 90m, 2h")).pilotField().onSubmit(add).frame(maxWidth: 200)
                Button("Add", action: add).buttonStyle(.pilot)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || awake.times.count >= Length.most)
                if awake.times != Length.standard { Button("Reset") { change(Length.standard) }.buttonStyle(.pilot) }
                Spacer(minLength: 0)
            }
            if let problem { FinePrint(text: problem, color: ink.red) }
        }
    }

    private func add() {
        guard let time = Length(word: draft) else { return problem = Length.refused(draft) }
        if change(awake.times + [time]) { draft = "" }
    }

    /// The times changed, or why not under the field.
    @discardableResult private func change(_ times: [Length]) -> Bool {
        do throws(ControlError) { try awake.setTimes(times) } catch { problem = error.message; return false }
        problem = nil
        return true
    }
}
