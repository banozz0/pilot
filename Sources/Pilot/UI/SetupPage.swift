import CoreAudio
import CoreBluetooth
import PilotCore
import SwiftUI

/// What the Setup page reads the Mac through: the real system, or fakes in the offscreen renders, which read nothing of
/// the Mac's.
@MainActor
struct SetupDevices {
    var audio: AudioSystem
    var bluetooth: BluetoothSystem
    var wifi: WiFiSystem
    /// The displays model is the app's own, so a resolution waiting for Keep goes back even if the page closes.
    var displays: SetupDisplays
    /// The keyboard layouts come from the Look page's model (story 111), the one place Pilot switches them.
    var look: Look
    /// The brightness keys' switch (card agent-bo-95423314); none in the renders.
    var settings: PilotSettings?
    /// Each screen's brightness (story 144); none in the renders, which read nothing of the Mac's.
    var brightness: Brightness?
    /// System › Mouse's pointer speed (Q442); a fake's in the renders, so none moves the pointer.
    var pointer: PointerSpeed?
    /// What the cards' reads wait for, off the main thread: the Mac's `firstTouch`. None in the renders, whose fakes read
    /// at once, in the frame that builds the page.
    var warm: (@Sendable () async -> Void)?

    static var make: () -> SetupDevices = {
        SetupDevices(audio: CoreAudioSystem(), bluetooth: IOBluetoothSystem(), wifi: CoreWLANSystem(), displays: .shared, look: .shared,
                     settings: Engine.shared?.settings, brightness: ScreenBrightness.engine, pointer: .shared,
                     warm: { await firstTouch.value })
    }

    /// What a process pays the first time it reads the sound and the radio, once, off the main thread (T17): CoreAudio's
    /// connection to its daemon (37 to 55 ms) and IOBluetooth's and CoreBluetooth's loading (34 to 52 ms). The reads after
    /// it cost the main thread a few ms. Rings reads the same.
    nonisolated static let firstTouch = Task.detached(priority: .userInitiated) {
        CoreAudioSystem.connect()
        // The radio's power is read only once Bluetooth is allowed, as BluetoothPower.state reads it: IOBluetooth may ask.
        if CBManager.authorization == .allowedAlways, BluetoothPower.hasController { _ = BluetoothPower.getCall?() }
    }
}

/// Setup (round 8, Sven 2026-10-05, plan card 6Kx5FuzW2DU; on the kit, card agent-bo-95422898, design round 4 section 7):
/// the Mac's sound (its output and input), Wi-Fi, Bluetooth, displays, keep-awake, the keyboard layout and the mouse's
/// speeds, each changed in place inside Pilot on its own card with its keys; no More tab (Sven 2026-11-11, after 2276).
/// Where macOS refuses something to an app, an ⓘ says so instead of opening System Settings.
struct SetupPage: View {
    @Environment(\.ink) private var ink
    /// The app window shows: the page follows the Mac's changes only then (AppWindowModel.onScreen).
    let onScreen: Bool
    /// The section a key or a link asked for: the page opens it, scrolls there once and clears it (`tookSection`). A
    /// value and a closure, not a binding (topbar-search: a binding made again runs the page again).
    let section: SetupSection?
    let tookSection: () -> Void
    /// Two columns of cards once the page is `twoColumns` wide.
    @State private var wide = true
    @State private var sound: SetupSound
    @State private var bluetooth: SetupBluetooth
    @State private var wifi: SetupWiFi
    private let displays: SetupDisplays
    private let brightness: Brightness?
    /// Its cards read the Mac once already, and the latest reads asked for (`after`). A class, so setting it redraws
    /// nothing.
    @State private var read = Read()
    private final class Read {
        var yes = false
        var asked = 0
    }
    private let warm: (@Sendable () async -> Void)?
    private let look: Look
    private let settings: PilotSettings?
    private let pointer: PointerSpeed?
    private let awake = KeepAwake.shared

    static let intro = "Sound, network, screens and sleep, changed inside Pilot."

    /// The cards, in two columns once the page is wide.
    static let left: [SetupSection] = [.sound, .wifi, .keyboard, .mouse]
    static let right: [SetupSection] = [.displays, .bluetooth, .keepAwake]
    /// Every part's card, top to bottom as a narrow page stacks them.
    static let front = left + right
    static let twoColumns: CGFloat = 640

    /// `open` is the renders' old way in and changes nothing: every part shows at once.
    init(onScreen: Bool, section: SetupSection? = nil, tookSection: @escaping () -> Void = {}, open: SetupSection? = .sound,
         devices: SetupDevices = SetupDevices.make()) {
        self.onScreen = onScreen
        self.section = section
        self.tookSection = tookSection
        _sound = State(initialValue: SetupSound(audio: devices.audio))
        _bluetooth = State(initialValue: SetupBluetooth(bluetooth: devices.bluetooth))
        _wifi = State(initialValue: SetupWiFi(wifi: devices.wifi))
        displays = devices.displays
        brightness = devices.brightness
        look = devices.look
        settings = devices.settings
        pointer = devices.pointer
        warm = devices.warm
    }

    var body: some View {
        frontPage
        .onChange(of: onScreen, initial: true) {
            if onScreen { return after { start() } }
            stop()
            // Built hidden (ahead, or a first visit's first frame): every card read once, the sound without its watch, so
            // the page flips in whole rather than filling in once it shows (Sven on build 3268: "mac system page takes
            // so long to load").
            if !read.yes { after { start(following: false) } }
        }
        .onReceive(NotificationCenter.default.publisher(for: BluetoothPower.changed)) { _ in bluetooth.refreshPower() }
        .onDisappear { stop() }
    }

    /// `reads` after the frame that asked for them, once `warm` has paid the first touch off the main thread (T17), unless
    /// the window came or went since: then the later ask's reads run alone. The renders' fakes read at once.
    private func after(_ reads: @escaping () -> Void) {
        read.asked += 1
        guard let warm else { return reads() }
        let asked = read.asked
        Task {
            await warm()
            if asked == read.asked { reads() }
        }
    }

    /// The sound stops following, and reads asked for and not yet made are dropped.
    private func stop() {
        read.asked += 1
        sound.stop()
    }

    /// A link or the search lands on a card's place (AppSection.onFront) through KitLanding, a key on its part here.
    private var frontPage: some View {
        KitLanding { ScrollViewReader { proxy in
            KitPage(intro: Self.intro) {
                cards
            }
            // Hyper+Ctrl+A, B and W, or a pilot://open link, land on their part (card agent-bo-95422805).
            .onChange(of: section, initial: true) {
                guard let section else { return }
                proxy.scrollTo(section, anchor: .top)
                tookSection()
            }
        } }
    }

    /// Every card's reads: the sound, the radios, the screens, the layouts and the pointer; the sound followed only
    /// while `following`.
    private func start(following: Bool = true) {
        read.yes = true
        if following { sound.start() } else { sound.read() }
        bluetooth.start()
        wifi.start()
        displays.startOnPage()
        look.followLayouts()
        pointer?.refresh()
    }

    /// Each part's keys (SystemModule), in its own card (pages round 5, Sven on build 2354: "mute with sound bluetooth with
    /// bluetooth"): the Omarchy control-panel key that opens it in Pilot, the media keys and its switch. The keyboard
    /// layout has none; the mouse's cycle key is in its own rows.
    static func keys(_ part: SetupSection) -> [(action: String, label: String)] {
        switch part {
        case .sound: [("system.soundSettings", "Sound in Pilot"), ("media.volumeUp", "Volume up"), ("media.volumeDown", "Volume down"),
                      ("media.mute", "Mute")]
        case .wifi: [("system.wifiSettings", "Wi-Fi in Pilot"), ("system.wifi", "Wi-Fi on or off")]
        case .bluetooth: [("system.bluetoothSettings", "Bluetooth in Pilot"), ("system.bluetooth", "Bluetooth on or off")]
        case .displays: [("system.displaySettings", "Displays in Pilot")]
        case .keepAwake: [("system.keepAwake", "Keep awake on or off")]
        case .keyboard, .mouse: []
        }
    }

    // MARK: The cards

    /// Every part, each its own card with its controls and keys showing (Sven, 2026-10-07: "fill them with whats needed"),
    /// in two columns once the window is wide enough; nothing folds, so a link only scrolls to its part.
    /// Each column's cards built as they scroll in (page-switch-3: every card up front held a first visit 150 ms in a
    /// debug build, the ones under the fold about 60 of it), whole once a key or a link asks for a part.
    private var cards: some View {
        Group {
            if wide {
                HStack(alignment: .top, spacing: 14) {
                    PageStack(spacing: 14, asked: section != nil) { ForEach(Self.left, id: \.self) { card($0) } }
                    PageStack(spacing: 14, asked: section != nil) { ForEach(Self.right, id: \.self) { card($0) } }
                }
            } else {
                PageStack(spacing: 14, asked: section != nil) { ForEach(Self.front, id: \.self) { card($0) } }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // Two columns from the window's first size, 1000 pt beside the list (simplify-pages T17).
        .onGeometryChange(for: Bool.self) { $0.size.width >= Self.twoColumns } action: { wide = $0 }
        .padding(.top, 18)
    }

    /// A part's card, under its place where it has one (the keyboard layout's and the mouse's, which a link or the
    /// search lands on), else its part, which a key lands on.
    @ViewBuilder private func card(_ part: SetupSection) -> some View {
        let card = panel(part.title, symbol: part.symbol, info: info(part)) { summary(part) } content: {
            detail(part)
            keyRows(part)
        }
        if let place = part.place.section { card.id(place) } else { card.id(part) }
    }

    /// A part's keys at its card's foot, under their heading: the one that opens it in Pilot, its media keys and its switch.
    @ViewBuilder private func keyRows(_ part: SetupSection) -> some View {
        let keys = Self.keys(part)
        if !keys.isEmpty {
            heading("Keys", info: "Set key binds one; Keys lists every bind.")
            ForEach(Array(keys.enumerated()), id: \.element.action) { i, key in
                BlockRow(first: i == 0) {
                    Text(key.label)
                    Spacer()
                    BindKey(action: key.action)
                }
            }
        }
    }

    /// A card: its squircle, name, its rule as an ⓘ and how it stands, then its controls. Instrument's is its panel: the
    /// glyph, name and how it stands on a 44 pt header over a hairline, the rest under it.
    private func panel(_ title: String, symbol: String, info: String?, @ViewBuilder summary: () -> some View,
                       @ViewBuilder content: () -> some View) -> some View {
        Group {
            if ink.isInstrument {
                InstrumentBlock(title: title, symbol: symbol) {
                    HStack(spacing: 6) { summary().lineLimit(1); if let info { InfoMark(text: info) } }
                } content: { content() }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 12) {
                        Squircle(symbol: symbol)
                        Text(title).font(ink.ui(13.5, .semibold)).accessibilityAddTraits(.isHeader)
                        if let info { InfoMark(text: info) }
                        Spacer(minLength: 8)
                        summary().font(ink.ui(12.5)).foregroundStyle(ink.muted).lineLimit(1)
                    }
                    .padding(.bottom, 8)
                    content()
                }
                .padding(.horizontal, 16).padding(.vertical, 14)
                .blockSurface()
            }
        }
    }

    // MARK: Each part

    /// How a part stands, in a few words: "MacBook Pro Speakers · 62 %", "Home", "2 connected".
    @ViewBuilder private func summary(_ part: SetupSection) -> some View {
        switch part {
        case .sound:
            let side = sound.side(.output)
            let name = side.devices.first { $0.id == side.current }?.name ?? "No output"
            let level = side.muted == true ? "muted" : side.volume.map { "\(Int(($0.value * 100).rounded())) %" }
            Text([name, level].compactMap { $0 }.joined(separator: " · "))
        case .wifi:
            if let status = wifi.status {
                Text(status.on ? status.network ?? (wifi.location == .allowed ? "Not joined" : "On") : "Off")
            } else {
                Text(wifi.checked ? "No Wi-Fi" : "Reading…")
            }
        case .bluetooth:
            if let on = bluetooth.power { Text(on ? "On" : "Off") }
            else { Text(bluetooth.access == .denied ? "Not allowed" : bluetooth.access == .notAsked ? "Not allowed yet" : "—") }
        case .displays:
            if displays.displays.count == 1, let only = displays.displays.first { Text(only.mode.sizeLabel) }
            else { Text("\(displays.displays.count) screens") }
        case .keepAwake:
            Text(awake.isOn ? awake.until.map { "On until \($0.formatted(date: .omitted, time: .shortened))" } ?? "On" : "Off")
        case .keyboard:
            Text(look.layouts.first(where: \.isCurrent)?.name ?? "—")
        case .mouse:
            if let pointer { Text(pointer.current.map(PointerSpeed.label) ?? "—") }
        }
    }

    /// What macOS keeps from apps, or a part's rule, as an ⓘ.
    private func info(_ part: SetupSection) -> String? {
        switch part {
        case .sound: nil
        case .wifi: "Networks nearby and joining one are in macOS's Wi-Fi settings. Turning Wi-Fi on or off may need an administrator if macOS's Wi-Fi settings ask for one."
        case .bluetooth: "Paired devices, connecting and pairing are in macOS's Bluetooth settings. The Bluetooth switch uses a private macOS call, and hides if an update removes it."
        case .displays: "A new resolution goes back by itself in 15 s unless you keep it; a rotation stays unless you press Revert. Click a screen in the picture and an arrow to move it beside another, with Undo in the tip; the main display and mirroring stay with macOS."
        case .keepAwake: "Stops the display and the Mac sleeping while it is on; quitting Pilot ends it. A click on its menu bar item picks a time."
        case .keyboard: "Pilot switches between the layouts macOS has enabled and never adds or removes one; add more in System Settings › Keyboard › Text Input."
        case .mouse: "The speed is macOS's own Tracking speed: System Settings shows it too, and a mouse plugged in later gets it. Your mouse's DPI stays in the mouse."
        }
    }

    @ViewBuilder private func detail(_ part: SetupSection) -> some View {
        switch part {
        case .sound:
            heading("Output", info: "Click a device to play the Mac's sound through it.")
            level(.output)
            soundDevices(.output)
            if let settings {
                switchRow("One volume for every speaker", detail: "A new output takes the volume the last one had. Off, each keeps its own.",
                          info: "Holds however the output changes, in Pilot or in macOS, and carries the mute too. An output with a fixed volume, as some HDMI and DisplayPort screens have, is skipped.",
                          isOn: Bindable(settings).oneVolume)
            }
            // The input, its own place on the front (Sven, 2026-11-11, after 2276).
            VStack(alignment: .leading, spacing: 0) {
                heading("Input", info: "Click a device to record from it.")
                level(.input)
                soundDevices(.input)
            }
            .id(AppSection.soundInput)
            if let problem = sound.problem { problemLine(problem) }
        case .wifi:
            wifiSection
            if let problem = wifi.problem { problemLine(problem) }
        case .bluetooth: bluetoothSection
        case .displays: displaySection
        case .keepAwake:
            BlockRow(first: true) {
                Image(systemName: awake.isOn ? "cup.and.saucer.fill" : "moon.zzz").font(ink.ui(20))
                    .foregroundStyle(awake.isOn ? ink.warnText : ink.muted).frame(width: 28).accessibilityHidden(true)
                // The time left counts down by the minute while it shows, read now: the schedule's date is its minute's start,
                // which read a minute too many.
                TimelineView(.everyMinute) { _ in
                    Text(awake.state(at: .now)).font(ink.ui(14, .semibold))
                }
                .padding(.vertical, 8)
                InfoMark(text: "On, the display and the Mac stay awake for the time picked below.")
                Spacer()
                Toggle("Keep awake", isOn: Bindable(awake).switchedOn)
                    .toggleStyle(.pilotSwitch)
            }
            BlockRow {
                // Under its label: Keep awake's times are too many to sit beside it in a column (GitHub issue 4).
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) { Text("For"); InfoMark(text: "How long Keep awake stays on before the Mac may sleep again.") }
                    KeepAwakeTimePicker(times: awake.times, picked: awake.length) { awake.select($0) }
                }
                .padding(.vertical, 8)
            }
            KeepAwakeTimesEditor(awake: awake)
            if let problem = awake.problem { problemLine(problem) }
        case .keyboard:
            heading("Typing in", info: "Click a layout to type in it from now on.")
            ForEach(look.layouts, id: \.id) { layout in
                ChoiceRow(picked: layout.isCurrent, title: layout.name, detail: layout.isCurrent ? "In use" : nil) { look.pickLayout(layout.id) } glyph: {
                    Text(String(layout.name.prefix(2)).uppercased()).font(ink.mono(10.5)).fontWeight(.semibold)
                }
            }
            if let error = look.layoutError { problemLine(error) }
        case .mouse: mouseSection
        }
    }

    /// The pointer speed (Sven, Q440 to Q442): Slow, Normal or Fast picked and used, the slider on the picked one, the key
    /// that cycles them, and the way to the mouse's buttons on Keys.
    @ViewBuilder private var mouseSection: some View {
        if let pointer {
            let speed = pointer.current ?? pointer.saved[pointer.picked]
            BlockRow(first: true) {
                Text("Speed")
                InfoMark(text: "Picks a saved speed and uses it at once; the slider below changes the one picked.")
                Spacer()
                Segments(selection: Binding(get: { pointer.picked }, set: { pointer.pick($0) }),
                         options: PointerSpeed.names.enumerated().map { ($0, $1) }, label: "Pointer speed")
            }
            BlockRow {
                Text(PointerSpeed.names[pointer.picked])
                InfoMark(text: "0 to 3 in steps of 0.05, finer than System Settings' ten notches. Moves the pointer at once and saves into the speed picked above.")
                Spacer()
                KitSlider(value: Binding(get: { speed }, set: { pointer.set($0) }), range: PointerSpeed.range, step: PointerSpeed.step,
                          label: "\(PointerSpeed.names[pointer.picked]) pointer speed")
                Text(PointerSpeed.label(speed)).font(ink.mono(12)).monospacedDigit().frame(width: 34, alignment: .trailing)
            }
            BlockRow {
                Text("Cycle speeds")
                InfoMark(text: "Steps Slow, Normal, Fast and back to Slow, with the speed in a tip.")
                Spacer()
                BindKey(action: "system.pointerSpeedCycle")
            }
            BlockRow {
                Text("Mouse buttons")
                InfoMark(text: "Your mouse's extra buttons, bound to any action.")
                Spacer()
                Button(AppPlace(.mouse).path) { AppWindowController.shared.open(AppPlace(.mouse)) }.buttonStyle(.pilot)
            }
        }
    }

    private func problemLine(_ text: String) -> some View {
        FinePrint(text: text, color: ink.red).padding(.vertical, 6)
    }

    /// A list's heading with its ⓘ, which says what a click on one of its rows does (page map, Sven 2026-10-17: every
    /// row has an ⓘ; a list's says it once, over its rows).
    private func heading(_ text: String, info: String) -> some View {
        HStack(spacing: 6) { PartHeading(text: text); InfoMark(text: info).padding(.top, 8) }
    }

    @ViewBuilder private var displaySection: some View {
        if displays.displays.count > 1 {
            Arrangement(section: displays).padding(.bottom, 10)
        }
        ForEach(Array(displays.displays.enumerated()), id: \.element.id) { i, display in
            let unique = displays.displays.filter { $0.displayUUID == display.displayUUID }.count == 1
            let label = displays.nicknames.label(systemName: display.name, displayUUID: unique ? display.displayUUID : nil)
            BlockRow(first: i == 0 && displays.displays.count < 2) {
                TitledText(title: label, detail: displayDetail(display)).lineLimit(1).padding(.vertical, 4).help(label)
                InfoMark(text: "This screen's resolution and refresh rate; a change goes back by itself in 15 s unless you keep it.")
                if display.main { Chip(text: "main") }
                Spacer()
                if displays.offersPicker(display.id) {
                    let sizes = displays.sizes(for: display.id), rates = displays.rates(for: display.id)
                    Picker("Resolution", selection: Binding(get: { displays.selectedSize(for: display.id) ?? display.mode },
                                                            set: { displays.pick($0, for: display.id) })) {
                        ForEach(sizes, id: \.self) { Text($0.sizeLabel).tag($0) }
                    }
                    .labelsHidden().fixedSize()
                    if rates.count > 1 {
                        Picker("Refresh rate", selection: Binding(get: { displays.selectedRate(for: display.id) ?? display.mode },
                                                                  set: { displays.pick($0, for: display.id) })) {
                            ForEach(rates, id: \.self) { Text($0.rate ?? "?").tag($0) }
                        }
                        .labelsHidden().fixedSize()
                    }
                }
            }
            BlockRow {
                DisplayNicknameEditor(systemName: display.name, displayUUID: display.displayUUID, nicknames: displays.nicknames,
                                      identityIsUnique: unique)
                    .id(display.displayUUID)
                InfoMark(text: "Rename gives this screen a name of your own, shown only in Pilot.")
            }
            if let brightness { brightnessRow(display, brightness) }
            if let pending = displays.pending, pending.display == display.id {
                BlockRow {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text("Keep \(pending.new.label)? Going back in \(pending.secondsLeft(at: context.date)) s")
                    }
                    InfoMark(text: "Keep holds the new mode; Go back, or waiting, brings the old one back.")
                    Spacer()
                    Button("Go back") { displays.revert() }.buttonStyle(.pilot)
                    Button("Keep") { displays.keep() }.buttonStyle(.pilotPrimary)
                }
            }
        }
        // The keyboard's own brightness keys through Pilot (card agent-bo-95423314).
        if let settings, brightness != nil {
            switchRow("Brightness keys follow the focused window",
                      detail: "Your keyboard's brightness keys change the focused window's screen. Off, macOS keeps them.",
                      info: "The brightness keys dim or brighten the screen the focused window is on, the main one or not.",
                      isOn: Bindable(settings).brightnessKeys)
        }
        if let problem = displays.problem { problemLine(problem) }
    }

    /// One of Pilot's own switches in a card here, with what it does.
    private func switchRow(_ title: String, detail: String, info: String, isOn: Binding<Bool>) -> some View {
        BlockRow {
            TitledText(title: title, detail: detail).padding(.vertical, 4)
            InfoMark(text: info)
            Spacer()
            Toggle(title, isOn: isOn).toggleStyle(.pilotSwitch)
        }
    }

    /// A slider per screen, labelled with the route Pilot reaches it by (story 144); a screen that answers neither route
    /// says so, with what Sven can check.
    private func brightnessRow(_ display: DisplayInfo, _ brightness: Brightness) -> some View {
        let screen = brightness.screens[display.id]
        return BlockRow {
            Image(systemName: "sun.max.fill").foregroundStyle(ink.muted).frame(width: 16).accessibilityHidden(true)
            if let screen, let level = screen.level {
                KitSlider(value: Binding(get: { level }, set: { brightness.set(display.id, $0) }), label: "\(displays.nicknames.label(systemName: display.name, displayUUID: displays.displays.filter { $0.displayUUID == display.displayUUID }.count == 1 ? display.displayUUID : nil)) brightness")
                Text("\(Int((level * 100).rounded())) %").font(ink.mono(12)).foregroundStyle(ink.text2).monospacedDigit()
                    .frame(width: 44, alignment: .trailing)
            } else {
                Text(screen == nil ? "Reading brightness…" : screen?.ddcRefused == true ? "This adapter doesn't pass DDC" : "No brightness control")
                    .foregroundStyle(ink.muted)
                if let screen {
                    InfoMark(text: screen.ddcRefused
                        ? "The adapter or converter between the Mac and this monitor turns down DDC/CI, so no app can set its brightness. Use the monitor's own menu, or connect it with a cable or adapter that passes DDC/CI."
                        : "This screen answers neither Apple's brightness call nor DDC/CI. Check that DDC/CI is on in the monitor's own menu and that its cable doesn't run through a hub or converter.")
                }
            }
            Spacer()
            if let screen { Chip(text: screen.route.label) }
            if screen?.level != nil {
                InfoMark(text: "Sets this screen's brightness; the tag says how Pilot reaches it, Apple's own call or DDC/CI.")
            }
        }
    }

    /// "3440 × 1440 · 100 Hz · rotated 90°".
    private func displayDetail(_ display: DisplayInfo) -> String {
        display.mode.label + (display.rotation == 0 ? "" : " · rotated \(display.rotation)°")
    }

    @ViewBuilder private var wifiSection: some View {
        if let status = wifi.status {
            BlockRow(first: true) {
                TitledText(title: "Wi-Fi", detail: wifiState(status)).padding(.vertical, 4)
                InfoMark(text: "Turns this Mac's Wi-Fi on or off; the line under it is the network joined. macOS shows its name only to apps with Location access, which \(AppPlace(.permissions).path) asks.")
                Spacer()
                Toggle("Wi-Fi", isOn: Binding(get: { status.on }, set: { on in Task { await wifi.setPower(on) } })).toggleStyle(.pilotSwitch)
            }
        } else {
            BlockRow(first: true) { Text(wifi.checked ? "This Mac has no Wi-Fi" : "Reading Wi-Fi…").foregroundStyle(ink.muted) }
        }
        settingsRow("Networks", info: "The networks nearby and joining one are in macOS's own Wi-Fi settings.", button: "Wi-Fi Settings…",
                    pane: SetupWiFi.networksPane)
    }

    /// A row opening macOS's own settings for what the card leaves to them (Sven, 2026-11-26: "they open the actual Mac
    /// settings"), as the top bar's menus do.
    private func settingsRow(_ title: String, info: String, button: String, pane: String, first: Bool = false) -> some View {
        BlockRow(first: first) {
            Text(title)
            InfoMark(text: info)
            Spacer()
            Button(button) { SystemModule.pane(pane) }.buttonStyle(.pilot)
        }
    }

    /// "Home · -48 dBm · 866 Mbit/s", or the name hidden for want of Location access.
    private func wifiState(_ status: WiFiStatus) -> String {
        guard status.on else { return "Off" }
        let name = status.network ?? (wifi.location == .allowed ? "Not joined" : "Network name hidden by macOS")
        return ([name] + [status.signal.map { "\($0) dBm" }, status.rate.map { "\(Int($0)) Mbit/s" }].compactMap { $0 }).joined(separator: " · ")
    }

    /// The switch once Bluetooth is allowed, else why there is none, then the way to macOS's Bluetooth settings.
    @ViewBuilder private var bluetoothSection: some View {
        if let on = bluetooth.power {
            bluetoothSwitch(on)
        } else if bluetooth.access == .denied {
            problemLine(SetupBluetooth.deniedLine)
        } else if bluetooth.access == .notAsked {
            BlockRow(first: true) {
                Text("The switch shows once Pilot may use Bluetooth: \(AppPlace(.permissions).path) asks.").foregroundStyle(ink.muted)
                    .fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
            }
        }
        settingsRow("Devices", info: "Paired devices, connecting one and pairing a new one are in macOS's own Bluetooth settings.",
                    button: "Bluetooth Settings…", pane: SetupBluetooth.devicesPane, first: bluetooth.power == nil && bluetooth.access == .allowed)
    }

    /// The radio's switch (T47), and under it the warning that holds a turn off while Bluetooth keyboards and mice are the
    /// Mac's only input.
    @ViewBuilder private func bluetoothSwitch(_ on: Bool) -> some View {
        BlockRow(first: true) {
            TitledText(title: "Bluetooth", detail: bluetooth.powerProblem ?? (on ? "On" : "Off")).padding(.vertical, 4)
            InfoMark(text: "Turns this Mac's Bluetooth on or off. Off disconnects every Bluetooth device.")
            Spacer()
            Toggle("Bluetooth", isOn: Binding(get: { on }, set: { new in Task { await bluetooth.setPower(new) } }))
                .toggleStyle(.pilotSwitch).disabled(bluetooth.switching)
        }
        if let warning = bluetooth.offWarning {
            BlockRow {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(ink.warnText).accessibilityHidden(true)
                Text(warning).fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
                Spacer()
                Button("Cancel") { bluetooth.cancelOff() }.buttonStyle(.pilot)
                Button("Turn off") { Task { await bluetooth.confirmOff() } }.buttonStyle(.pilotPrimary)
            }
        }
    }

    /// Every device of one side of Sound, the one in use checked.
    @ViewBuilder private func soundDevices(_ direction: AudioDirection) -> some View {
        let side = sound.side(direction)
        if side.devices.isEmpty { BlockRow { Text("No \(direction.rawValue) device").foregroundStyle(ink.muted) } }
        HidingList(list: .sound(direction), items: side.devices, keys: { $0.keys(among: side.devices) }, name: \.name, inUse: { $0.id == side.current }) { device, _ in
            let symbol = SetupGlyph.device(device.name, input: direction == .input)
            ChoiceRow(picked: device.id == side.current, title: device.name, detail: device.id == side.current ? "In use" : nil) {
                sound.pick(device.id, direction)
            } glyph: { Image(systemName: symbol).font(ink.ui(13)) }
        }
    }

    @ViewBuilder private func level(_ direction: AudioDirection) -> some View {
        let side = sound.side(direction)
        let fixed = "This device sets its own volume; macOS gives apps no slider for it."
        if side.volume != nil || side.muted != nil {
            BlockRow {
                Image(systemName: direction == .output ? "speaker.fill" : "mic.fill").foregroundStyle(ink.muted).frame(width: 16)
                    .accessibilityHidden(true)
                if let volume = side.volume {
                    if volume.settable {
                        KitSlider(value: Binding(get: { Double(sound.shownLevel(direction)) }, set: { sound.setVolume(Float($0), direction) }),
                                  label: "\(direction.rawValue.capitalized) volume")
                    } else {
                        Text("Fixed volume").foregroundStyle(ink.muted)
                        InfoMark(text: fixed)
                        Spacer()
                    }
                    Text("\(Int((sound.shownLevel(direction) * 100).rounded())) %").font(ink.mono(12)).foregroundStyle(ink.text2).monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                    if volume.settable { InfoMark(text: "Drag to set the \(direction.rawValue) volume of the device in use.") }
                } else {
                    Text("No volume").foregroundStyle(ink.muted)
                    InfoMark(text: "This device has no volume macOS shows to apps.")
                    Spacer()
                }
                if let muted = side.muted {
                    Spacer(minLength: 12)
                    Text("Mute").foregroundStyle(ink.text2)
                    Toggle("Mute", isOn: Binding(get: { muted }, set: { sound.setMuted($0, direction) })).toggleStyle(.pilotSwitch)
                }
            }
        } else if side.current != nil {
            BlockRow {
                Text("Fixed volume").foregroundStyle(ink.muted)
                InfoMark(text: fixed)
            }
        }
    }
}

extension SetupSection {
    var title: String {
        switch self {
        case .sound: "Sound"
        case .wifi: "Wi-Fi"
        case .bluetooth: "Bluetooth"
        case .displays: "Displays"
        case .keepAwake: "Keep awake"
        case .keyboard: "Keyboard layout"
        case .mouse: "Mouse"
        }
    }

    var symbol: String {
        switch self {
        case .sound: "speaker.wave.2"
        case .wifi: "wifi"
        case .bluetooth: "dot.radiowaves.left.and.right"
        case .displays: "display"
        case .keepAwake: "cup.and.saucer"
        case .keyboard: "keyboard"
        case .mouse: "computermouse"
        }
    }
}

/// Where the screens sit, as macOS's Displays settings draws them: each a box to scale, the main one with a menu bar
/// along its top. A click picks a screen to move (Sven 2026-10-30), outlined in the accent; the arrows under the picture
/// put it left of, right of, above or below another, the side it is on now lit. With three or more screens a pick says
/// which other. A screen dragged and dropped lands against the nearest free edge (Sven 2026-10-31).
struct Arrangement: View {
    @Environment(\.ink) private var ink
    let section: SetupDisplays
    @State private var picked: CGDirectDisplayID?
    @State private var other: CGDirectDisplayID?
    /// The card being dragged and how far, in the picture's points.
    @State private var drag: Drag?

    struct Drag: Equatable {
        let display: CGDirectDisplayID
        let by: CGSize
    }

    static let info = "Click a screen, then an arrow to put it left of, right of, above or below the other, centred along that edge; or drag it where you want it and it snaps to the nearest edge. It applies at once; Undo in the tip puts it back."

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
            InfoMark(text: Self.info)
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

/// One choice among a part's devices or layouts: what it is, its name, and the one in use lit with a check.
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

/// Equal on what it shows from (on screen, the section asked for),
/// shown `.equatable()` by the window's part: its closures, made again with the part, never compare equal, so the
/// whole page was built again as its kept part was hidden, shown or put back (topbar-search; page-switch-4's Binds fix).
extension SetupPage: Equatable {
    nonisolated static func == (a: Self, b: Self) -> Bool {
        MainActor.assumeIsolated {
            a.onScreen == b.onScreen && a.section == b.section
        }
    }
}

/// Keep awake's times (GitHub issue 4): the bar menu's chips and For's picks, each with its ×, a field that adds one and
/// Reset while they differ from the shipped ones.
private struct KeepAwakeTimesEditor: View {
    typealias Length = KeepAwake.Length
    @Environment(\.ink) private var ink
    let awake: KeepAwake
    @State private var draft = ""
    /// Why the last word typed was refused.
    @State private var problem: String?

    var body: some View {
        BlockRow {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("Times")
                    InfoMark(text: "The bar item's menu and For offer these: until off and up to \(Length.most) lengths from a minute to a day.")
                }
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
            .padding(.vertical, 8)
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
