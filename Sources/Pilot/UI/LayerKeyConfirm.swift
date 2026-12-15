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
            Text("Caps Lock goes back to Caps Lock and a tap no longer sends Escape. Hyper is \(keys.label) until you change it again on \(AppPlace(.hyperKey).path).")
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

    /// A key from Press a key joins the ones on, as its tick does; the line saying why when it cannot.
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

/// Press a key (GitHub #3): the next key pressed in Pilot's window becomes a layer key, for a keyboard with no side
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
    var line: String { said ?? (isListening ? "Press the key to use as Hyper. Esc cancels." : Self.hint) }
    var button: String { isListening ? "Cancel" : "Press a key…" }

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

/// A Press a key control, drawn by its page: it owns the listener, so listening redraws it alone, and stops as it goes.
struct PressAKey<Content: View>: View {
    @State private var listener = LayerKeyListener()
    /// Takes the key; a line to show when it cannot be used.
    let pick: (LayerKey) -> String?
    /// The line and the button's title, and the button's press.
    @ViewBuilder let content: (LayerKeyListener, @escaping () -> Void) -> Content

    var body: some View {
        content(listener) { listener.toggle(pick) }.onDisappear { listener.stop() }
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
            .floating()
        }
    }
}
