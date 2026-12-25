import PilotCore
import SwiftUI

/// Story 160's password settings, on Extras › Bitwarden: its length and symbols, and how long the copied password stays
/// before the pasteboard is cleared. Bitwarden's bw makes it. Rows alone, no block.
struct PasswordsBlock: View {
    @Environment(\.ink) private var ink
    @Bindable var settings: PasswordSettings

    init(settings: PasswordSettings = .shared) { self.settings = settings }

    var body: some View {
        VStack(spacing: 0) {
            BlockRow(first: true) {
                label("Length", "How many characters each new password has. It mixes capital and small letters with digits.")
                Stepper(value: $settings.length, in: PasswordSettings.lengths) {
                    Text("\(settings.length)").font(ink.mono(12)).foregroundStyle(ink.text2)
                }
                .accessibilityLabel("Length").accessibilityValue("\(settings.length) characters")
            }
            .landingRing("passwords.length")
            BlockRow { Toggle("Symbols", isOn: $settings.symbols).toggleStyle(.pilotSwitchRow(info: "Adds symbols such as ! and # to new passwords. Turn this off for a site that refuses them.")) }
                .landingRing("passwords.symbols")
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
