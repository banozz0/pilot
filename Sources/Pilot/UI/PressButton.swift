import SwiftUI

/// A button for what stays on screen all day (the bars, the docks): pressed, dragged off, drawn and read by VoiceOver as
/// SwiftUI's Button, without the focus, keyboard and menu machinery a Button keeps for each one. No bar or dock takes the
/// keyboard, so none of it is used there; six bars and two docks hold 10 MB less (55.8 to 45.6, Q785, 2026-12-22). Where
/// `takesKeyboard` is not off (the overflow's list, the settings previews) it is SwiftUI's Button.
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
    @Environment(\.takesKeyboard) private var takesKeyboard

    var body: some View {
        if takesKeyboard {
            let button = Button(action: action) { label }
            switch look {
            case .plain: button.buttonStyle(.plain)
            case .kit: button.buttonStyle(.kitPress)
            }
        } else {
            LightPress(look: look, action: action, label: label)
        }
    }
}

extension EnvironmentValues {
    /// Whether the window these views stand in can take the keyboard; a bar's and a dock's never does (TopBarView, DockView).
    @Entry var takesKeyboard = true
}

private struct LightPress<Label: View>: View {
    let look: PressButton<Label>.Look
    let action: () -> Void
    let label: Label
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
        case .kit: label.kitPressed(pressed)
        }
    }
}
