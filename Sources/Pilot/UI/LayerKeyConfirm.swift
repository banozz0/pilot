import AppKit
import Observation
import PilotCore
import SwiftUI

/// The layer keys a pick would leave, waiting on LayerKeyConfirm.
struct LayerKeyChange: Identifiable {
    let keys: [LayerKey]
    var id: String { keys.rawValues }
}

/// The confirm before Caps Lock stops being Hyper (card agent-bo-95422775): on 2026-10-05 a stray click moved Hyper to
/// right Command with no question, and Sven lost Hyper. Settings › General and onboarding share it.
struct LayerKeyConfirm: View {
    let keys: [LayerKey]
    let confirm: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Make \(keys.label) the Hyper key?").font(.system(size: 15, weight: .semibold))
            Text("Caps Lock works as Caps Lock again, and tapping it no longer sends Escape. Your Hyper key is \(keys.label) until you change it on \(AppPlace(.hyperKey).path).")
                .foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Use \(keys.label)", action: confirm).buttonStyle(.pilotPrimary)
            }
        }
        .padding(20)
        .frame(width: 380)
        .pilotSheet()
    }

    /// Keys picked: a pick that turns Caps Lock off waits in `asking` for the confirm, any other applies at once.
    static func pick(_ keys: [LayerKey], _ settings: PilotSettings, from source: LayerKeySource, asking: Binding<LayerKeyChange?>) {
        if LayerKey.asksFirst(from: settings.layerKeys, to: keys) { asking.wrappedValue = LayerKeyChange(keys: keys) }
        else { settings.setLayerKeys(keys, from: source) }
    }

    /// A key from Choose your Hyper joins the ones on, as its tick does; the line saying why when it cannot.
    static func add(_ key: LayerKey, _ settings: PilotSettings, asking: Binding<LayerKeyChange?>) -> String? {
        if let refusal = LayerKey.refusal(adding: key, to: settings.layerKeys) { return refusal }
        pick(settings.layerKeys + [key], settings, from: .settings, asking: asking)
        return nil
    }

    /// A key's tick over `pick`: on adds it, off takes it out; the last one left stays on.
    static func ticked(_ key: LayerKey, _ settings: PilotSettings, from source: LayerKeySource,
                       asking: Binding<LayerKeyChange?>) -> Binding<Bool> {
        Binding(get: { settings.layerKeys.contains(key) },
                set: { on in pick(on ? settings.layerKeys + [key] : settings.layerKeys.filter { $0 != key }, settings, from: source, asking: asking) })
    }
}

/// Choose your Hyper (GitHub #3): the next key pressed in Pilot's window becomes a layer key, for a keyboard with no side
/// modifiers of its own. It hears Pilot's own key events, not the tap's: the settings process has no tap, and onboarding
/// asks before Accessibility. So a key macOS takes first (F11 showing the desktop) never gets here.
@MainActor @Observable
final class LayerKeyListener {
    /// What happened to the last press, one line under the control; nil shows the hint.
    private(set) var said: String?
    @ObservationIgnored private var press = LayerKeyPress()
    private var monitor: Any?
    var isListening: Bool { monitor != nil }
    @ObservationIgnored private var resign: (any NSObjectProtocol)?

    static let hint = "Any F key, F1 to F20, a keypad key or right Shift"
    /// What it says while it listens, or said of the last press. Caps Lock is named: while it is Hyper the tap takes it.
    var note: String? { said ?? (isListening ? "Press the key you want as Hyper, or Esc to cancel. For Caps Lock, click it instead." : nil) }
    var line: String { note ?? Self.hint }
    var button: String { isListening ? "Cancel" : "Choose your Hyper…" }

    /// Starts listening, or stops while it listens; `pick` takes the key and answers a line to show, nil for none.
    func toggle(_ pick: @escaping (LayerKey) -> String?) {
        guard !isListening else { return stop() }
        (press, said) = (LayerKeyPress(), nil)
        // Every key is taken while it listens, so Return never presses Continue nor Space this button.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            MainActor.assumeIsolated { self?.hear(event, pick) ?? false } ? nil : event
        }
        resign = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stop() }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        if let resign { NotificationCenter.default.removeObserver(resign) }
        (monitor, resign) = (nil, nil)
    }

    /// True takes the event.
    func hear(_ event: NSEvent, _ pick: (LayerKey) -> String?) -> Bool {
        let kind: KeyEvent.Kind = event.type == .keyDown ? .keyDown : event.type == .keyUp ? .keyUp : .flagsChanged
        let e = KeyEvent(kind: kind, keyCode: Int64(event.keyCode), flags: UInt64(event.modifierFlags.rawValue))
        switch press.hear(e) {
        case .waiting: break
        case .cancelled: said = nil; stop()
        case .picked(let key): stop(); said = pick(key)
        case .refused(let why): said = why
        case .shortcut: said = nil; stop(); return false
        }
        return true
    }
}

/// A Choose your Hyper control, drawn by its page: it owns the listener, so listening redraws it alone, and stops as it goes or its page is left.
struct PressAKey<Content: View>: View {
    @State private var listener = LayerKeyListener()
    /// Takes the key; a line to show when it cannot be used.
    let pick: (LayerKey) -> String?
    /// The line and the button's title, and the button's press.
    @ViewBuilder let content: (LayerKeyListener, @escaping () -> Void) -> Content

    var body: some View {
        content(listener) { listener.toggle(pick) }.onPageLeave { listener.stop() }
    }
}

/// The Hyper keys to pick one of, a radio each, then Choose your Hyper: onboarding's Hyper step and Binds' first ask.
struct HyperKeyRows: View {
    @Environment(\.style) private var style
    let choices: [LayerKey]
    let picked: [LayerKey]
    /// What a key breaks as Hyper, its row's alert (Onboarding.hyperBreaks).
    let breaks: (LayerKey) -> String?
    let pick: (LayerKey) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(choices) { key in
                let on = picked.contains(key), breaks = breaks(key)
                Button { pick(key) } label: {
                    HStack(spacing: 12) {
                        InstrumentRadio(on: on)
                        SetupTitled(title: key.label, detail: Onboarding.hyperDetail(key), alert: breaks)
                        Spacer(minLength: 8)
                        InstrumentKey(text: key.symbol, hyper: on)
                    }
                    .padding(.horizontal, 18).padding(.vertical, 12).frame(minHeight: 52)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(breaks ?? "")
                .accessibilityAddTraits(on ? .isSelected : [])
                InstrumentRule()
            }
            PressAKey { pick($0); return nil } content: { listener, press in
                HStack(spacing: 12) {
                    SetupTitled(title: "Another key", detail: listener.line)
                    Spacer(minLength: 8)
                    Button(listener.button, action: press).buttonStyle(InstrumentButtonStyle())
                }
                .padding(.horizontal, 18).padding(.vertical, 12).frame(minHeight: 52)
            }
        }
    }
}

/// The Hyper keys at the top of Binds (Sven, 2026-12-15), a chip each that is on or off as General's switches are, then
/// Choose your Hyper.
struct HyperKeyChips: View {
    @Environment(Engine.self) private var engine
    @Environment(\.style) private var style
    @State private var confirming: LayerKeyChange?

    var body: some View {
        let settings = engine.settings
        PressAKey { LayerKeyConfirm.add($0, settings, asking: $confirming) } content: { listener, press in
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 12) {
                    Text("Hyper key").styleText(\.strong).foregroundStyle(style.color(\.text)).fixedSize().frame(height: 26)
                    Flow(spacing: 6, lineSpacing: 6) {
                        ForEach(LayerKey.listed(with: settings.layerKeys)) { key in
                            let on = settings.layerKeys.contains(key), locked = LayerKey.isLocked(key, in: settings.layerKeys)
                            InstrumentChip(title: key.label, on: on) {
                                // The last one on stays on, so Hyper always has a key.
                                if !locked { LayerKeyConfirm.ticked(key, settings, from: .settings, asking: $confirming).wrappedValue.toggle() }
                            }
                            .disabled(locked && !on).help(key.note)
                        }
                    }
                    Button(listener.button, action: press).buttonStyle(InstrumentButtonStyle()).help(LayerKeyListener.hint).fixedSize()
                }
                if let note = listener.note { Text(note).styleText(\.caption).foregroundStyle(style.color(\.text2)) }
            }
        }
        .layerKeyConfirm($confirming, settings: settings, from: .settings)
    }
}

/// Binds until a Hyper key is chosen (Sven, 2026-12-15): the page grey and still behind a card asking for one, on the page
/// alone, so the window's other pages stay reachable. The pick is saved as General's is, and the page comes alive.
struct HyperKeyAsk: ViewModifier {
    @Environment(Engine.self) private var engine

    func body(content: Content) -> some View {
        let asks = !engine.settings.layerKeyChosen
        content
            .disabled(asks).allowsHitTesting(!asks).accessibilityHidden(asks)
            .grayscale(asks ? 1 : 0).opacity(asks ? 0.3 : 1)
            .overlay {
                if asks { HyperKeyCard().padding(20).floating() }
            }
    }
}

private struct HyperKeyCard: View {
    @Environment(Engine.self) private var engine
    @Environment(\.style) private var style
    @State private var picked = LayerKey.capsLock
    /// Read once, as onboarding reads them.
    @State private var keyboards = BluetoothPower.keyboardVendors()
    @State private var breaks: [LayerKey: String] = [:]

    var body: some View {
        InstrumentPanel(title: "Assign your Hyper key") {
            Text(OnboardingModel.hyperAbout).styleText(\.body).foregroundStyle(style.color(\.text2))
                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 18).padding(.vertical, 12)
            InstrumentRule()
            // On a page too short for every key the keys scroll, the button below in sight.
            ViewThatFits(in: .vertical) {
                rows
                ScrollView { rows }
            }
            InstrumentRule()
            HStack {
                Spacer()
                Button("Use \(picked.label)") { engine.settings.setLayerKeys([picked], from: .settings) }
                    .keyboardShortcut(.defaultAction).buttonStyle(InstrumentButtonStyle(kind: .primary))
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
        }
        .frame(maxWidth: 560)
        .background(style.color(\.canvas), in: RoundedRectangle(cornerRadius: style.radii.card, style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 24, y: 8)
        .task {
            for key in LayerKey.allCases { breaks[key] = Onboarding.hyperBreaks(key, bound: engine.boundLabel) }
        }
    }

    private var rows: some View {
        HyperKeyRows(choices: Onboarding.hyperChoices(keyboards: keyboards, current: [picked]), picked: [picked], breaks: { breaks[$0] }) { picked = $0 }
    }
}

extension View {
    /// Shows LayerKeyConfirm while `asking` holds keys; Confirm applies them from `source`, Cancel keeps the keys as they were.
    func layerKeyConfirm(_ asking: Binding<LayerKeyChange?>, settings: PilotSettings, from source: LayerKeySource) -> some View {
        sheet(item: asking) { change in
            LayerKeyConfirm(keys: change.keys, confirm: {
                settings.setLayerKeys(change.keys, from: source)
                asking.wrappedValue = nil
            }, cancel: { asking.wrappedValue = nil })
        }
    }
}
