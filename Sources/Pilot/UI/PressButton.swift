import SwiftUI

/// A button for what stays on screen all day (the bars, the docks): pressed, dragged off, drawn and read by VoiceOver as
/// SwiftUI's Button, without the focus, keyboard and menu machinery a Button keeps for each one. No bar or dock takes the
/// keyboard, so none of it is used there; six bars and two docks hold 10 MB less (55.8 to 45.6, Q785, 2026-12-22). In a
/// window that takes the keyboard, use Button.
/// `_onButtonGesture` is Button's own gesture, public but underscored: PressButtonTests holds it to Button's behaviour.
struct PressButton<Label: View>: View {
    enum Look {
        /// `.buttonStyle(.plain)`'s: dimmed while pressed or disabled.
        case plain
        /// KitPressStyle's: scaled while pressed.
        case kit
    }

    var look = Look.plain
    let action: () -> Void
    @ViewBuilder let label: Label
    @Environment(\.isEnabled) private var enabled
    @State private var pressed = false

    var body: some View {
        drawn
            ._onButtonGesture(pressing: { pressed = $0 }, perform: action)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, action)
    }

    @ViewBuilder private var drawn: some View {
        switch look {
        case .plain: label.opacity(!enabled ? 0.5 : pressed ? 0.75 : 1)
        case .kit: label.scaleEffect(pressed ? Kit.pressScale : 1).animation(Kit.press, value: pressed)
        }
    }
}
