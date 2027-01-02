import PilotCore
import SwiftUI

/// The slider of a spacer's width on the Menu bar page, saved once, as it is let go. One that goes during its drag, with its page,
/// lets go too: a bar left held saves no later edit.
struct SpacerSlider: View {
    let store: BarItemsStore

    var body: some View {
        let width = BarSpacer.width(store.settings.entry(.spacer))
        Slider(value: Binding(get: { BarSpacer.width(store.settings.entry(.spacer)) }, set: { store.settings.setSpacer(width: $0) }),
               in: BarSpacer.widths) { editing in if editing { store.hold() } else { store.release() } }
            .accessibilityLabel("Spacer width")
            .accessibilityValue("\(Int(width)) points")
            .onDisappear { store.release() }
    }
}
