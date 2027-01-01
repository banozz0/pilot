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
    /// The keyboard layouts come from the Themes page's model (story 111), the one place Pilot switches them.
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

/// Mac › System (round 8, Sven 2026-10-05, plan card 6Kx5FuzW2DU; five short cards since Sven, 2026-12-29, Q871): the
/// sound's devices and volumes, each screen's brightness, Wi-Fi and Bluetooth on or off, the mouse's speed with the keyboard
/// layout, and keep awake, each changed in place inside Pilot. What is set once is a press away: More… on Sound and Displays
/// and Keep awake's Edit times… open popups. Their keys, the saved Slow, Normal and Fast and the mouse's buttons are on Keys.
struct SetupPage: View {
    @Environment(\.ink) private var ink
    /// The app window shows: the page follows the Mac's changes only then (AppWindowModel.onScreen).
    let onScreen: Bool
    /// The section a key or a link asked for: the page scrolls there once and clears it (`tookSection`). A
    /// value and a closure, not a binding (topbar-search: a binding made again runs the page again).
    let section: SetupSection?
    let tookSection: () -> Void
    /// Two columns of cards once the page is `twoColumns` wide.
    @State private var wide = true
    @State private var sound: SetupSound
    @State private var bluetooth: SetupBluetooth
    @State private var wifi: SetupWiFi
    /// The popup open: Sound's, Displays' or Keep awake's times.
    @State private var popup: Popup?
    private enum Popup: String, Identifiable { case sound, displays, times; var id: String { rawValue } }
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

    /// The cards, in two columns once the page is wide.
    private enum Card: Hashable { case sound, displays, radios, pointing, keepAwake }
    private static let left: [Card] = [.sound, .radios, .keepAwake], right: [Card] = [.displays, .pointing]
    /// Every card, top to bottom as a narrow page stacks them.
    private static let front: [Card] = [.sound, .displays, .radios, .pointing, .keepAwake]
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
        .sheet(item: $popup) { popup in
            Group {
                switch popup {
                case .sound: SoundPopup(sound: sound, settings: settings)
                case .displays: DisplaysPopup(displays: displays, settings: brightness == nil ? nil : settings)
                case .times: SettingsPopup(title: "Keep awake times", detail: "Keep awake shows these times here and in the menu bar.",
                                           size: CGSize(width: 480, height: 280)) { KeepAwakeTimesEditor(awake: awake) }
                }
            }
            .pilotSheet()
        }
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
            KitPage { cards }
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

    // MARK: The cards

    /// Built as they scroll in (page-switch-3), whole once a key or a link asks for a part.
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

    /// Each card or row under the place a link, the search or a key lands on.
    @ViewBuilder private func card(_ card: Card) -> some View {
        switch card {
        case .sound:
            InstrumentBlock(title: "Sound", symbol: "speaker.wave.2", trailing: { more(.sound, of: "Sound") }) {
                device(.output, first: true)
                device(.input).id(AppSection.soundInput)
                if let problem = sound.problem { problemLine(problem) }
            }
            .id(SetupSection.sound)
        case .displays:
            InstrumentBlock(title: "Displays", symbol: "sun.max", trailing: { more(.displays, of: "Displays") }) {
                ForEach(Array(displays.displays.enumerated()), id: \.element.id) { i, display in
                    brightnessRow(display, first: i == 0)
                    PendingMode(displays: displays, display: display.id)
                }
                if let problem = displays.problem { problemLine(problem) }
            }
            .id(SetupSection.displays)
        case .radios:
            InstrumentBlock(title: "Wi-Fi and Bluetooth", symbol: "wifi") {
                wifiRow.id(SetupSection.wifi)
                bluetoothRows.id(SetupSection.bluetooth)
            }
        case .pointing:
            InstrumentBlock(title: "Mouse and keyboard", symbol: "computermouse") {
                if let pointer { speedRow(pointer).id(AppSection.mouseSpeed) }
                layoutRow.id(AppSection.keyboardLayout)
                if let error = look.layoutError { problemLine(error) }
            }
        case .keepAwake:
            InstrumentBlock(title: "Keep awake", symbol: "cup.and.saucer", trailing: {
                Toggle("Keep awake", isOn: Bindable(awake).switchedOn).toggleStyle(.pilotSwitch).labelsHidden()
                    .help("The screen and the Mac stay awake while this is on.")
            }) {
                BlockRow(first: true) {
                    // The time left counts down by the minute while it shows, read now: the schedule's date is its minute's
                    // start, which read a minute too many.
                    if awake.isOn { TimelineView(.everyMinute) { _ in Text(awake.state(at: .now)) } } else { Text("For") }
                    Spacer()
                    awakeTimes
                }
                if let problem = awake.problem { problemLine(problem) }
            }
            .id(AppSection.keepAwake)
        }
    }

    private func more(_ popup: Popup, of title: String) -> some View {
        Button("More…") { self.popup = popup }.buttonStyle(.pilot).accessibilityLabel("More of \(title)")
    }

    private func problemLine(_ text: String) -> some View {
        FinePrint(text: text, color: ink.red).padding(.vertical, 6)
    }

    // MARK: Sound

    /// One side of Sound: its glyph, which mutes, the device in use to pick from those not hidden, and its volume.
    private func device(_ direction: AudioDirection, first: Bool = false) -> some View {
        let side = sound.side(direction), output = direction == .output
        let symbol = output ? "speaker.wave.2.fill" : "mic.fill"
        let devices = HiddenRows.shared.split(side.devices, in: .sound(direction), keys: { $0.keys(among: side.devices) }, inUse: { $0.id == side.current }).shown
        return BlockRow(first: first) {
            if let muted = side.muted {
                Button { sound.setMuted(!muted, direction) } label: {
                    Image(systemName: muted ? (output ? "speaker.slash.fill" : "mic.slash.fill") : symbol).frame(width: 18, height: 24).contentShape(.rect)
                }
                .buttonStyle(.plain).foregroundStyle(muted ? ink.warnText : ink.muted)
                .help(muted ? "Unmute" : "Mute").accessibilityLabel(output ? "Mute" : "Mute microphone").accessibilityAddTraits(muted ? .isSelected : [])
            } else { Image(systemName: symbol).foregroundStyle(ink.muted).frame(width: 18).accessibilityHidden(true) }
            if devices.isEmpty {
                Text(output ? "No speakers" : "No microphone").foregroundStyle(ink.muted)
            } else {
                Picker(output ? "Speakers" : "Microphone", selection: Binding(get: { side.current }, set: { if let id = $0 { sound.pick(id, direction) } })) {
                    if side.current == nil { Text(output ? "No speakers" : "No microphone").tag(AudioDeviceID?.none) }
                    ForEach(devices, id: \.id) { Text($0.name).tag(Optional($0.id)) }
                }
                .labelsHidden().frame(maxWidth: 220, alignment: .leading)
            }
            Spacer(minLength: 8)
            if let volume = side.volume, volume.settable {
                KitSlider(value: Binding(get: { Double(sound.shownLevel(direction)) }, set: { sound.setVolume(Float($0), direction) }),
                          label: "\(direction.rawValue.capitalized) volume", width: 150)
            } else if side.current != nil {
                Text("Fixed volume").foregroundStyle(ink.muted).help("This device sets its own volume, so macOS has no slider for it.")
            }
        }
    }

    // MARK: Displays

    /// A screen's brightness (story 144); one that answers neither route says so, with what to check as its tip.
    private func brightnessRow(_ display: DisplayInfo, first: Bool) -> some View {
        let screen = brightness?.screens[display.id], label = displays.label(display)
        return BlockRow(first: first) {
            Text(label).lineLimit(1).help(label)
            Spacer(minLength: 8)
            if brightness == nil {
                Text(display.mode.sizeLabel).foregroundStyle(ink.muted)
            } else if let level = screen?.level {
                KitSlider(value: Binding(get: { level }, set: { brightness?.set(display.id, $0) }), label: "\(label) brightness", width: 150)
                    .help("Brightness")
            } else {
                Text(screen == nil ? "Reading brightness…" : screen?.ddcRefused == true ? "This adapter doesn't pass DDC" : "No brightness control")
                    .foregroundStyle(ink.muted)
                    .help(screen == nil ? "" : screen?.ddcRefused == true
                        ? "Pilot sets the brightness over DDC, and the adapter between the Mac and this monitor doesn't pass it on. Use the monitor's own menu, or another cable or adapter."
                        : "Check that DDC/CI is on in the monitor's own menu, and that its cable doesn't run through a hub.")
            }
        }
    }

    // MARK: Wi-Fi and Bluetooth

    @ViewBuilder private var wifiRow: some View {
        BlockRow(first: true) {
            if let status = wifi.status {
                Text("Wi-Fi")
                Spacer()
                Toggle("Wi-Fi", isOn: Binding(get: { status.on }, set: { on in Task { await wifi.setPower(on) } })).toggleStyle(.pilotSwitch)
            } else {
                Text(wifi.checked ? "This Mac has no Wi-Fi" : "Reading Wi-Fi…").foregroundStyle(ink.muted)
            }
        }
        .help(wifi.status.map(wifiState) ?? "")
        if let problem = wifi.problem { problemLine(problem) }
    }

    /// "Home · -48 dBm · 866 Mbit/s", or the name hidden for want of Location access.
    private func wifiState(_ status: WiFiStatus) -> String {
        guard status.on else { return "Off" }
        let name = status.network ?? (wifi.location == .allowed ? "Not joined" : "Network name hidden by macOS")
        return ([name] + [status.signal.map { "\($0) dBm" }, status.rate.map { "\(Int($0)) Mbit/s" }].compactMap { $0 }).joined(separator: " · ")
    }

    /// The radio's switch (T47) once Bluetooth is allowed, else why there is none; under it the warning that holds a turn off
    /// while Bluetooth keyboards and mice are the Mac's only input.
    @ViewBuilder private var bluetoothRows: some View {
        if let on = bluetooth.power {
            BlockRow {
                Text("Bluetooth")
                Spacer()
                if let problem = bluetooth.powerProblem { Text(problem).foregroundStyle(ink.muted) }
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
        } else if bluetooth.access == .denied {
            problemLine(SetupBluetooth.deniedLine)
        } else if bluetooth.access == .notAsked {
            BlockRow {
                Text("The Bluetooth switch shows up when you let Pilot use Bluetooth in \(AppPlace(.permissions).path).").foregroundStyle(ink.muted)
                    .fixedSize(horizontal: false, vertical: true).padding(.vertical, 6)
            }
        }
    }

    // MARK: Mouse, keyboard and keep awake

    /// The pointer speed, saved into the picked one of Slow, Normal and Fast, which Keys' Cycle speeds steps through.
    private func speedRow(_ pointer: PointerSpeed) -> some View {
        let speed = pointer.current ?? pointer.saved[pointer.picked]
        return BlockRow(first: true) {
            Text("Mouse speed")
            Spacer(minLength: 8)
            KitSlider(value: Binding(get: { speed }, set: { pointer.set($0) }), range: PointerSpeed.range, step: PointerSpeed.step, label: "Mouse speed", width: 150)
                .help("This is the pointer speed of macOS itself, now \(PointerSpeed.label(speed)) of 3.")
        }
    }

    private var layoutRow: some View {
        BlockRow(first: pointer == nil) {
            Text("Keyboard layout")
            Spacer(minLength: 8)
            Menu {
                Group {
                    ForEach(look.layouts, id: \.id) { layout in
                        Toggle(layout.name, isOn: Binding(get: { layout.isCurrent }, set: { _ in look.pickLayout(layout.id) }))
                    }
                    Divider()
                    Button("Add a layout…") { SystemModule.pane("com.apple.Keyboard-Settings.extension") }
                }
                .menuRows()
            } label: {
                HStack(spacing: 6) {
                    Text(look.currentLayout?.name ?? "—")
                    Image(systemName: "chevron.up.chevron.down").font(ink.system(9, weight: .semibold)).foregroundStyle(ink.muted)
                }
            }
            .menuStyle(.button).buttonStyle(.pilot).menuIndicator(.hidden).fixedSize()
            .help("You see the layouts that are turned on in macOS. To add one, pick Add a layout…. It opens Keyboard in System Settings, where you press Edit… under Text Input.")
            .accessibilityLabel("Keyboard layout").accessibilityValue(look.currentLayout?.name ?? "none")
        }
    }

    /// How long keep awake stays on, and the way to change the lengths it offers.
    private var awakeTimes: some View {
        Menu {
            Group {
                ForEach(awake.times, id: \.self) { time in
                    Toggle(time.title, isOn: Binding(get: { time == awake.length }, set: { _ in awake.select(time) }))
                }
                Divider()
                Button("Edit times…") { popup = .times }
            }
            .menuRows()
        } label: {
            // The style draws no arrows of its own, and without them it reads as a button.
            HStack(spacing: 6) {
                Text(awake.length.title)
                Image(systemName: "chevron.up.chevron.down").font(ink.system(9, weight: .semibold)).foregroundStyle(ink.muted)
            }
        }
        .menuStyle(.button).buttonStyle(.pilot).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Keep awake for").accessibilityValue(awake.length.title)
    }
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
