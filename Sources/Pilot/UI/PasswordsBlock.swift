import PilotCore
import SwiftUI

/// Story 160's password settings under Generate a password on Launcher › Abilities (page map, Sven 2026-10-17: a
/// command's settings under the command): its length and symbols, and how long the
/// copied password stays before the pasteboard is cleared. Bitwarden's bw makes it. Rows alone, no block: the
/// Abilities list draws them beneath the ability's row.
struct PasswordsBlock: View {
    @Environment(\.ink) private var ink
    @Bindable var settings: PasswordSettings

    init(settings: PasswordSettings = .shared) { self.settings = settings }

    var body: some View {
        VStack(spacing: 0) {
            BlockRow {
                label("Length", "How many characters each new password has. It mixes capital and small letters with digits.")
                Stepper(value: $settings.length, in: PasswordSettings.lengths) {
                    Text("\(settings.length)").font(ink.mono(12)).foregroundStyle(ink.text2)
                }
                .accessibilityLabel("Length").accessibilityValue("\(settings.length) characters")
            }
            .landingRing("passwords.length")
            SwitchRow(title: "Symbols", info: "Adds symbols like ! and # to new passwords. Turn this off for sites that don't allow them.",
                      key: "passwords.symbols", isOn: $settings.symbols)
            BlockRow {
                label("Clear after", "How long a new password stays on your clipboard. Pilot then clears it, unless you have copied something else.")
                Picker("Clear after", selection: $settings.clearAfter) {
                    ForEach(PasswordSettings.clearChoices, id: \.self) { Text($0 < 120 ? "\($0) seconds" : "\($0 / 60) minutes").tag($0) }
                }
                .labelsHidden().fixedSize()
            }
            .landingRing("passwords.clearAfter")
        }
    }

    private func label(_ title: String, _ info: String) -> some View {
        HStack(spacing: 6) { Text(title); InfoMark(text: info) }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
