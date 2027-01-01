import AppKit
import PilotCore
import SwiftUI

/// Command held alone in the window shows each area's key on its tab (Sven, Q888): after 0.4 s, so ⌘F and ⌘W never flash
/// them; gone once Command is let go, another modifier joins it, or the window is no longer the one typed into.
@MainActor
final class CommandHold {
    static let wait = Duration.milliseconds(400)
    private let more: PanelMore
    private var monitor: Any?
    private var waiting: Task<Void, Never>?

    init(_ more: PanelMore) { self.more = more }

    /// Listens only while `on`: a spare window, or one behind other apps, keeps no monitor.
    func listen(_ on: Bool) {
        guard on != (monitor != nil) else { return }
        guard on else {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            return show(false)
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.hear(event) }
            return event
        }
    }

    private func hear(_ event: NSEvent) {
        // A key pressed with Command is a shortcut: the wait ends. Keys already shown stay, so ⌘2 then ⌘3 reads on.
        guard event.type == .flagsChanged else { waiting?.cancel(); return }
        guard event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command else { return show(false) }
        waiting?.cancel()
        waiting = Task { [weak self] in
            try? await Task.sleep(for: Self.wait)
            if !Task.isCancelled { self?.show(true) }
        }
    }

    private func show(_ on: Bool) {
        waiting?.cancel()
        if more.keysShown != on { more.keysShown = on }
    }
}

/// Runs the window's CommandHold while the window is key; a view of its own, so the window gaining or losing the keyboard
/// redraws nothing else.
struct CommandHoldWatch: View {
    let model: AppWindowModel
    let more: PanelMore
    @State private var hold: CommandHold?

    var body: some View {
        Color.clear
            .onChange(of: model.isKey, initial: true) { _, key in
                if key, hold == nil { hold = CommandHold(more) }
                hold?.listen(key)
            }
            .onDisappear { hold?.listen(false) }
            .accessibilityHidden(true)
    }
}

/// An area's key as a cap: what a tab shows in its icon's place, and More's rows at their end, while Command is held.
struct PanelKeyCap: View {
    @Environment(\.style) private var style
    let area: AppArea
    /// The open tab's: filled in the text's colour.
    var on = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        Text(area.key.uppercased()).font(style.font(\.key, size: 11.5)).foregroundStyle(style.color(on ? \.onInverse : \.text))
            .fixedSize().padding(.horizontal, 5).frame(minWidth: 22, minHeight: 20)
            .background(style.color(on ? \.inverse : \.raised), in: shape)
            .overlay { if !on { shape.strokeBorder(style.color(\.line2)) } }
            .accessibilityHidden(true)
    }
}
